//! The two pipelines of a meeting together: what the microphone hears of the loudspeaker is not printed.
use cuelingo_audio::echo::{EchoGate, EchoReference};
use cuelingo_audio::pipeline::{Echo, Pipeline, Shared};
use cuelingo_audio::protocol::Out;
use cuelingo_audio::stt::{ModelProvider, Recognizer, Timings, Transcriber};
use serde_json::Value;
use std::io::Write;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};
use std::time::Instant;

#[derive(Clone, Default)]
struct Buffer(Arc<Mutex<Vec<u8>>>);

impl Write for Buffer {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(data);
        Ok(data.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

struct NoModel;

impl ModelProvider for NoModel {
    fn load(
        &self,
        _: &str,
        _: &mut dyn FnMut(f64),
    ) -> Result<(Box<dyn Recognizer>, Timings), String> {
        Err("not needed".into())
    }
}

/// A cloud meeting whose streams are fed by hand, at the times the test says.
struct Meeting {
    system: Pipeline,
    mic: Pipeline,
    out: Buffer,
}

impl Meeting {
    fn new() -> Self {
        let out = Buffer::default();
        let shared = Shared {
            out: Out::new(Box::new(out.clone())),
            transcriber: Arc::new(Transcriber::new(Arc::new(NoModel))),
            cloud: Arc::new(AtomicBool::new(true)),
            timings: Arc::default(),
        };
        let (clock, played) = (Instant::now(), Arc::new(EchoReference::default()));
        let gate = Box::new(Mutex::new(EchoGate::new(played.clone())));
        Self {
            system: Pipeline::with_echo("system", shared.clone(), clock, Echo::Remember(played)),
            mic: Pipeline::with_echo("mic", shared, clock, Echo::Drop(gate)),
            out,
        }
    }

    /// Both streams in 20 ms buffers from `from_ms`; the microphone's buffers arrive `late_ms` later.
    fn play(&self, system: &[i16], mic: &[i16], from_ms: i64, late_ms: i64) {
        for i in 0..system.len().max(mic.len()).div_ceil(320) {
            let now = from_ms + (i as i64 + 1) * 20;
            let part = |s: &[i16]| s.chunks(320).nth(i).map(<[i16]>::to_vec);
            if let Some(chunk) = part(system) {
                self.system.feed_at(&chunk, now);
            }
            if let Some(chunk) = part(mic) {
                self.mic.feed_at(&chunk, now + late_ms);
            }
        }
    }

    fn utterances(&self, stream: &str) -> Vec<(i64, i64)> {
        let text = String::from_utf8(self.out.0.lock().unwrap().clone()).unwrap();
        text.lines()
            .map(|l| serde_json::from_str::<Value>(l).unwrap())
            .filter(|l| l["type"] == "utterance" && l["stream"] == stream)
            .map(|l| (l["startMs"].as_i64().unwrap(), l["endMs"].as_i64().unwrap()))
            .collect()
    }
}

/// Two seconds of something voice-like, then one of silence.
fn voice(seed: u32, amplitude: f64) -> Vec<i16> {
    let (mut state, mut y) = (seed, 0.0);
    let mut out: Vec<i16> = (0..32_000)
        .map(|_| {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            y = 0.7 * y + 0.3 * (f64::from(state) / 2_147_483_648.0 - 1.0);
            (amplitude * y * 32_767.0) as i16
        })
        .collect();
    out.resize(48_000, 0);
    out
}

fn echo_of(system: &[i16], delay_ms: usize) -> Vec<i16> {
    let mut out = vec![0; delay_ms * 16];
    out.extend(system.iter().map(|s| s / 6));
    out.truncate(system.len());
    out
}

fn mix(a: &[i16], b: &[i16]) -> Vec<i16> {
    a.iter().zip(b).map(|(a, b)| a + b).collect()
}

#[test]
fn a_sentence_from_the_loudspeaker_is_printed_once() {
    let meeting = Meeting::new();
    let system = voice(1, 0.6);
    meeting.play(&system, &echo_of(&system, 90), 0, 0);
    assert_eq!(meeting.utterances("system").len(), 1);
    assert_eq!(meeting.utterances("mic"), vec![]);
}

#[test]
fn the_user_is_kept_over_the_loudspeaker_and_after_it() {
    let meeting = Meeting::new();
    let system = voice(1, 0.6);
    let over = mix(&echo_of(&system, 90), &voice(2, 0.3));
    meeting.play(&system, &over, 0, 0);
    meeting.play(&vec![0; 48_000], &voice(3, 0.3), 3_000, 0);
    assert_eq!(meeting.utterances("system").len(), 1);
    assert_eq!(meeting.utterances("mic").len(), 2);
}

#[test]
fn echo_is_still_found_after_the_microphone_was_off() {
    let meeting = Meeting::new();
    let system = voice(1, 0.6);
    meeting.play(&system, &echo_of(&system, 90), 0, 0);
    // Off for three seconds while the other side goes on talking, then on again.
    meeting.mic.close();
    meeting.play(&voice(4, 0.6), &[], 3_000, 0);
    let system = voice(5, 0.6);
    meeting.play(&system, &echo_of(&system, 90), 6_000, 0);
    assert_eq!(meeting.utterances("mic"), vec![]);
    meeting.play(&vec![0; 48_000], &voice(6, 0.3), 9_000, 0);
    let kept = meeting.utterances("mic");
    assert_eq!(kept.len(), 1);
    assert!((8_800..9_200).contains(&kept[0].0), "{kept:?}");
}

#[test]
fn echo_is_still_found_after_system_buffers_came_late_all_at_once() {
    let meeting = Meeting::new();
    // Three seconds of system audio, the last one silent, delivered in one instant.
    for chunk in voice(4, 0.6).chunks(320) {
        meeting.system.feed_at(chunk, 3_000);
    }
    let system = voice(1, 0.6);
    meeting.play(&system, &echo_of(&system, 90), 3_000, 0);
    assert_eq!(meeting.utterances("mic"), vec![]);
}

/// Whether each sentence starts where it was said, within 100 ms; it may carry 200 ms of what came before.
fn starts_at(got: &[(i64, i64)], said: &[i64]) -> bool {
    got.len() == said.len()
        && got
            .iter()
            .zip(said)
            .all(|((at, _), ms)| (ms - 300..=ms + 100).contains(at))
}

#[test]
fn sentences_keep_their_time_after_the_output_device_was_reopened() {
    let meeting = Meeting::new();
    meeting.play(&voice(1, 0.6), &[], 0, 0);
    // The device goes away one second into a sentence and is back seven seconds later.
    meeting.play(&voice(2, 0.6)[..16_000], &[], 3_000, 0);
    meeting.system.close();
    meeting.play(&voice(3, 0.6), &[], 11_000, 0);
    let got = meeting.utterances("system");
    assert!(starts_at(&got, &[0, 3_000, 11_000]), "{got:?}");
    // The sentence that was cut ends there; it does not wait for the device.
    assert!((3_900..=4_100).contains(&got[1].1), "{got:?}");
}

#[test]
fn both_streams_count_from_the_start_of_the_meeting() {
    let meeting = Meeting::new();
    meeting.play(&[], &voice(1, 0.3), 0, 0);
    // Nothing plays, so no system audio is delivered, until half a minute in.
    meeting.play(&voice(2, 0.6), &[], 30_000, 0);
    let (mic, system) = (meeting.utterances("mic"), meeting.utterances("system"));
    assert!(starts_at(&mic, &[0]), "{mic:?}");
    assert!(starts_at(&system, &[30_000]), "{system:?}");
}
