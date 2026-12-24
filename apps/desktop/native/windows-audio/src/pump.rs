//! Turns what a device delivers (any rate, interleaved f32) into the 16 kHz mono Int16 the rest of the sidecar
//! takes, and hands it to the sink. Kept apart from WASAPI so it runs and is tested on any platform.
use crate::capture::{Captured, SampleSink};
use crate::resample::Resampler;
use std::time::{Duration, Instant};

/// A device that delivers nothing for this long is recording nothing: WASAPI may send no packets while nothing
/// plays. Longer than the silence that ends a sentence, so a sentence is never cut earlier than usual.
pub const IDLE: Duration = Duration::from_millis(800);

pub struct Pump {
    resampler: Resampler,
    scratch: Vec<i16>,
    /// When samples last came; `None` once the sink was told that nothing comes.
    heard: Option<Instant>,
}

impl Pump {
    /// `None` for a device format that makes no sense (zero rate or channels).
    pub fn new(input_rate: u32, channels: u16, now: Instant) -> Option<Self> {
        Some(Self {
            resampler: Resampler::new(input_rate, channels)?,
            // Room for a few hundred ms so steady-state pushes do not allocate.
            scratch: Vec::with_capacity(16_000),
            heard: Some(now),
        })
    }

    /// Resamples what came since the last call and passes it on; call it regularly, also with nothing. Silence
    /// in gives silence out (never skipped), so the segmenter keeps seeing time pass.
    pub fn push(&mut self, interleaved: &[f32], now: Instant, sink: &mut SampleSink) {
        if interleaved.is_empty() {
            if self.heard.is_some_and(|at| now - at >= IDLE) {
                self.heard = None;
                sink(Captured::Closed);
            }
            return;
        }
        self.heard = Some(now);
        self.scratch.clear();
        self.resampler.process_f32(interleaved, &mut self.scratch);
        if !self.scratch.is_empty() {
            sink(Captured::Samples(&self.scratch));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[derive(Default)]
    struct Got {
        samples: Vec<i16>,
        closed: usize,
    }

    fn collecting() -> (SampleSink, Arc<Mutex<Got>>) {
        let got = Arc::new(Mutex::new(Got::default()));
        let sink_got = got.clone();
        let sink: SampleSink = Box::new(move |captured| {
            let mut got = sink_got.lock().unwrap();
            match captured {
                Captured::Samples(s) => got.samples.extend_from_slice(s),
                Captured::Closed => got.closed += 1,
            }
        });
        (sink, got)
    }

    #[test]
    fn rejects_a_device_format_that_makes_no_sense() {
        assert!(Pump::new(0, 2, Instant::now()).is_none());
        assert!(Pump::new(48_000, 0, Instant::now()).is_none());
    }

    #[test]
    fn one_second_of_48k_stereo_becomes_about_16k_mono_samples() {
        let (mut sink, got) = collecting();
        let now = Instant::now();
        let mut pump = Pump::new(48_000, 2, now).unwrap();
        let chunk = vec![0.25f32; 48_000 * 2 / 10]; // 100 ms
        for _ in 0..10 {
            pump.push(&chunk, now, &mut sink);
        }
        let n = got.lock().unwrap().samples.len();
        // The filter holds back a few samples of history; one second in gives within 1 % out.
        assert!((15_800..=16_000).contains(&n), "got {n} samples");
    }

    #[test]
    fn silence_is_still_delivered() {
        let (mut sink, got) = collecting();
        let now = Instant::now();
        let mut pump = Pump::new(16_000, 1, now).unwrap();
        pump.push(&[0.0; 1_600], now, &mut sink);
        assert_eq!(got.lock().unwrap().samples.len(), 1_600);
    }

    #[test]
    fn a_device_that_goes_quiet_is_reported_once_each_time() {
        let (mut sink, got) = collecting();
        let start = Instant::now();
        let mut pump = Pump::new(16_000, 1, start).unwrap();
        let at = |ms| start + Duration::from_millis(ms);
        pump.push(&[], at(780), &mut sink);
        assert_eq!(got.lock().unwrap().closed, 0);
        for ms in [800, 820, 5_000] {
            pump.push(&[], at(ms), &mut sink);
        }
        assert_eq!(got.lock().unwrap().closed, 1);
        pump.push(&[0.0; 320], at(6_000), &mut sink);
        pump.push(&[], at(6_780), &mut sink);
        assert_eq!(got.lock().unwrap().closed, 1);
        pump.push(&[], at(6_800), &mut sink);
        assert_eq!(got.lock().unwrap().closed, 2);
    }
}
