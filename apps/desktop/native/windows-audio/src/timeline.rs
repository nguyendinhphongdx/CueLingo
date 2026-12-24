//! Where a stream's samples sit on the meeting's shared clock, in 16 kHz samples.
//! Port of `CaptureTimeline.swift`.
//!
//! Late audio and missing audio look the same when the first late buffer arrives, so a hole is only counted
//! after the capture said it was closed. Taking a mere stall for a hole would cut the sentence and count that
//! time twice.
//!
//! Unlike the Swift one, a stream starts closed at clock zero, not at its first sample: Windows may deliver no
//! system audio at all until something plays, and both streams must agree on when the meeting began. Because zero
//! is known, each hole also puts right whatever error had built up before it (short holes, dropped buffers).

pub struct CaptureTimeline {
    origin: i64,
    fed: i64,
    closed: bool,
}

impl Default for CaptureTimeline {
    fn default() -> Self {
        Self {
            origin: 0,
            fed: 0,
            closed: true,
        }
    }
}

impl CaptureTimeline {
    /// Clock position of the stream's sample zero, as of the latest buffer.
    pub fn origin(&self) -> i64 {
        self.origin
    }

    /// The capture was closed or fell silent: nothing is recorded until the next buffer.
    pub fn close(&mut self) {
        self.closed = true;
    }

    /// `position` is the clock when the last of `count` samples arrived. Returns how many samples were never
    /// recorded before them. Buffers that arrive together must be added together: after a hole, the first one
    /// would otherwise count the others as missing.
    pub fn add(&mut self, count: usize, position: i64) -> usize {
        let count = count as i64;
        let missing = if std::mem::take(&mut self.closed) {
            (position - count - self.fed).max(0)
        } else {
            0
        };
        self.fed += missing + count;
        self.origin = position - self.fed;
        missing as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const BUFFER: usize = 320;

    /// Feeds `count` buffers arriving on time from `start`; returns the samples reported missing.
    fn play(timeline: &mut CaptureTimeline, start: i64, count: i64) -> usize {
        (1..=count)
            .map(|i| timeline.add(BUFFER, start + i * BUFFER as i64))
            .sum()
    }

    #[test]
    fn a_stall_followed_by_its_buffers_all_at_once_loses_no_time() {
        let mut timeline = CaptureTimeline::default();
        assert_eq!(play(&mut timeline, 0, 50), 0);
        for _ in 0..40 {
            assert_eq!(timeline.add(BUFFER, 90 * BUFFER as i64), 0);
        }
        assert_eq!(timeline.origin(), 0);
    }

    #[test]
    fn time_while_the_capture_was_closed_is_counted_once() {
        let mut timeline = CaptureTimeline::default();
        play(&mut timeline, 0, 50);
        timeline.close();
        timeline.close();
        let reopened = 50 * BUFFER as i64 + 16_000;
        assert_eq!(play(&mut timeline, reopened, 50), 16_000);
        assert_eq!(timeline.origin(), 0);
    }

    #[test]
    fn a_hole_puts_right_the_short_ones_before_it() {
        let mut timeline = CaptureTimeline::default();
        // Half a second goes missing twenty times, each too short for the capture to report.
        for i in 0..20 {
            play(&mut timeline, i * (16_000 + 8_000), 50);
        }
        timeline.close();
        play(&mut timeline, 20 * 24_000 + 80_000, 1);
        assert_eq!(timeline.origin(), 0);
    }

    #[test]
    fn a_hole_puts_right_time_that_was_counted_twice() {
        let mut timeline = CaptureTimeline::default();
        play(&mut timeline, 0, 50);
        timeline.close();
        for _ in 0..80 {
            timeline.add(BUFFER, 48_000);
        }
        timeline.close();
        play(&mut timeline, 160_000, 1);
        assert_eq!(timeline.origin(), 0);
    }

    #[test]
    fn a_stream_that_starts_late_starts_at_its_place_on_the_clock() {
        let mut timeline = CaptureTimeline::default();
        assert_eq!(play(&mut timeline, 50_000, 10), 50_000);
        assert_eq!(timeline.origin(), 0);
    }
}
