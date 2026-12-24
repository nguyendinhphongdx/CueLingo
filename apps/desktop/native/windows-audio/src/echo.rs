//! Tells whether a microphone sentence is only the loudspeaker heard again.
//! Port of `EchoGate.swift`; both run `native/fixtures/echo.json`.
//!
//! Second by second: find the delay at which the system audio shows up in the microphone (GCC-PHAT), fit the
//! loudspeaker-to-microphone path at that delay, and look at how much of the microphone it leaves unexplained,
//! over the whole second and in 50 ms steps so that a short "yes" is not lost in it. The delay alone is not
//! enough, because it is just as clear while the user talks over the loudspeaker. Anything the loudspeaker does
//! not explain makes the whole sentence the user's: a line too many beats losing their words.
use std::f64::consts::PI;
use std::sync::{Arc, Mutex};

/// Longest sentence (25 s in the cloud mode) plus room for the lag search.
const CAPACITY: usize = 30 * 16_000;
/// Buffers arrive with some jitter; only a longer hole means that nothing was playing (WASAPI loopback then
/// delivers no packets) or capture restarted.
const GAP: i64 = 200 * 16;
/// The other way round, a stall whose buffers then came all at once or a fast device clock puts this ahead of
/// the clock, where the echo would soon seem to come before its cause.
const AHEAD: i64 = 50 * 16;
/// Measured on MacBook speakers: echo 158 or more, unrelated audio 16 at most.
const MIN_PEAK: f64 = 30.0;
/// Same recordings: echo alone 3 to 9 %, the user talking over it 66 to 83 %.
const MAX_UNEXPLAINED: f64 = 0.30;
const BLOCK: usize = 16_000;
/// A word over the echo: two steps of 50 ms in a row with this much left, at least half of what the microphone
/// heard. In the prototype real echo never did this in 56 windows; without the pair, single clicks would.
const STEP: usize = 800;
const STEP_RMS: f64 = 0.008;
const STEP_SHARE: f64 = 0.5;
const MAX_LAG: usize = 8_000;
/// The microphone's buffers can arrive a little before the system's. Much more than that is not an echo but the
/// user's own voice coming back from the other side, and must not be dropped.
const MAX_LEAD: usize = 800;
/// 50 ms of room, starting 10 ms before the delay found.
const TAPS: usize = 800;
const LEAD: i64 = 160;
const FFT_SIZE: usize = 65_536;
/// The segmenter's idea of voice, and the 100 ms of it that make a second worth judging.
const VOICE_RMS: f64 = 0.012;
const MIN_VOICED_FRAMES: usize = 5;
const SILENCE: f64 = 1e-4;

/// The last seconds of system audio on the meeting's shared clock, in memory only. Positions are 16 kHz
/// samples since the clock started.
#[derive(Default)]
pub struct EchoReference(Mutex<Heard>);

#[derive(Default)]
struct Heard {
    samples: Vec<f32>,
    end: i64,
}

impl EchoReference {
    /// `arrival` is the clock position at which the last sample of `chunk` arrived.
    pub fn append(&self, chunk: &[i16], arrival: i64) {
        let Ok(mut heard) = self.0.lock() else {
            return;
        };
        let start = arrival - chunk.len() as i64;
        let hole = start - heard.end;
        if heard.samples.is_empty() || hole > CAPACITY as i64 {
            heard.samples.clear();
            heard.end = start;
        } else if hole > GAP {
            let filled = heard.samples.len() + hole as usize;
            heard.samples.resize(filled, 0.0);
            heard.end = start;
        }
        heard
            .samples
            .extend(chunk.iter().map(|&s| f32::from(s) / 32768.0));
        heard.end += chunk.len() as i64;
        if heard.end - arrival > AHEAD {
            heard.end = arrival;
        }
        // Trimmed in steps, so the buffer is not shifted on every packet.
        if heard.samples.len() > CAPACITY + 16_000 {
            let extra = heard.samples.len() - CAPACITY;
            heard.samples.drain(..extra);
        }
    }

    /// `count` samples from `start`; zero where nothing was heard.
    fn window(&self, start: i64, count: usize) -> Vec<f64> {
        let mut out = vec![0.0; count];
        if let Ok(heard) = self.0.lock() {
            let first = heard.end - heard.samples.len() as i64;
            for position in start.max(first)..(start + count as i64).min(heard.end) {
                out[(position - start) as usize] =
                    f64::from(heard.samples[(position - first) as usize]);
            }
        }
        out
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Own,
    Echo,
    Undecided,
}

pub struct EchoGate {
    reference: Arc<EchoReference>,
    fft: Fft,
    // The sentence in progress. Its place on the clock is fixed the first time it is seen, so that later
    // arrival jitter does not move it against the delay already found.
    id: String,
    start: i64,
    judged: usize,
    lag: Option<i64>,
    own: bool,
}

impl EchoGate {
    pub fn new(reference: Arc<EchoReference>) -> Self {
        Self {
            reference,
            fft: Fft::new(FFT_SIZE),
            id: String::new(),
            start: 0,
            judged: 0,
            lag: None,
            own: false,
        }
    }

    /// `start` is the clock position of the first sample. A sentence still in progress is `Undecided` until
    /// its first second is there. Once a sentence is the user's it stays so.
    pub fn judge(&mut self, id: &str, samples: &[f32], start: i64, last: bool) -> Verdict {
        if id != self.id {
            self.id = id.to_string();
            self.start = start;
            self.judged = 0;
            self.lag = None;
            self.own = false;
        }
        if self.own {
            return Verdict::Own;
        }
        while self.judged + BLOCK <= samples.len() {
            if !self.explained(samples, self.judged, BLOCK) {
                return self.keep();
            }
            self.judged += BLOCK;
        }
        if last {
            // The rest, stretched back to a full second when the sentence is that long.
            let from = samples.len().saturating_sub(BLOCK);
            if self.judged < samples.len() && !self.explained(samples, from, samples.len() - from) {
                return self.keep();
            }
            // Nothing loud enough to tell: not proven to be an echo.
            return if self.lag.is_none() {
                self.keep()
            } else {
                Verdict::Echo
            };
        }
        if self.lag.is_some() {
            return Verdict::Echo;
        }
        // Nobody was talking on the other side, so there is nothing to wait for.
        let around = self
            .reference
            .window(self.start - MAX_LAG as i64, samples.len() + MAX_LAG);
        if rms(&around) < SILENCE {
            self.keep()
        } else {
            Verdict::Undecided
        }
    }

    fn keep(&mut self) -> Verdict {
        self.own = true;
        Verdict::Own
    }

    /// True when the loudspeaker accounts for these samples, or when there is no voice in them.
    fn explained(&mut self, samples: &[f32], from: usize, count: usize) -> bool {
        let mic: Vec<f64> = samples[from..from + count]
            .iter()
            .map(|&s| f64::from(s))
            .collect();
        let voiced = mic.chunks(320).filter(|f| rms(f) > VOICE_RMS).count();
        if voiced < MIN_VOICED_FRAMES {
            return true;
        }
        let position = self.start + from as i64;
        let lag = match self.lag {
            Some(lag) => lag,
            None => {
                let around = self
                    .reference
                    .window(position - MAX_LAG as i64, count + MAX_LAG + MAX_LEAD);
                if rms(&around) < SILENCE {
                    return false;
                }
                let (peak, lag) = self.delay(&mic, &around);
                if peak < MIN_PEAK {
                    return false;
                }
                self.lag = Some(lag);
                lag
            }
        };
        // Starts one filter length early, for what is still ringing when these samples begin.
        let played = self
            .reference
            .window(position - lag + LEAD - TAPS as i64, count + TAPS);
        if rms(&played[TAPS..]) < SILENCE {
            return false;
        }
        let left = self.residual(&mic, &played);
        if energy(&left) > MAX_UNEXPLAINED * energy(&mic) {
            return false;
        }
        let mut in_a_row = 0;
        for from in (0..count / STEP).map(|step| step * STEP) {
            let rest = rms(&left[from..from + STEP]);
            in_a_row = if rest > STEP_RMS && rest > STEP_SHARE * rms(&mic[from..from + STEP]) {
                in_a_row + 1
            } else {
                0
            };
            if in_a_row == 2 {
                return false;
            }
        }
        true
    }

    /// GCC-PHAT: how far the best delay stands out from the median, and that delay in samples.
    fn delay(&self, mic: &[f64], around: &[f64]) -> (f64, i64) {
        let (re, im) = self.fft.pair(around, mic);
        // Spectra of the two real signals come out of one transform; conj(played) * mic, magnitude removed.
        let mut out_re = vec![0.0; FFT_SIZE];
        let mut out_im = vec![0.0; FFT_SIZE];
        for k in 0..FFT_SIZE {
            let ((xr, xi), (yr, yi)) = split(&re, &im, k);
            let (r, i) = (xr * yr + xi * yi, xr * yi - xi * yr);
            let size = (r * r + i * i).sqrt() + 1e-9;
            out_re[k] = r / size;
            out_im[k] = i / size;
        }
        self.fft.inverse(&mut out_re, &mut out_im);
        // `around` starts MAX_LAG early, so a delay of d puts the peak at d - MAX_LAG.
        let values: Vec<f64> = (0..=MAX_LAG + MAX_LEAD)
            .map(|i| out_re[(i + FFT_SIZE - MAX_LAG - MAX_LEAD) % FFT_SIZE].abs())
            .collect();
        let mut best = 0;
        for (index, value) in values.iter().enumerate() {
            if *value > values[best] {
                best = index;
            }
        }
        let mut sorted = values.clone();
        sorted.sort_by(f64::total_cmp);
        let median = sorted[sorted.len() / 2];
        (
            values[best] / median.max(1e-12),
            best as i64 - MAX_LEAD as i64,
        )
    }

    /// What is left of the microphone after the best 50 ms filter over what was played (`TAPS` samples longer).
    fn residual(&self, mic: &[f64], played: &[f64]) -> Vec<f64> {
        let (re, im) = self.fft.pair(&played[TAPS..], mic);
        // Autocorrelation in the real part and cross-correlation in the imaginary part of one inverse transform.
        let mut out_re = vec![0.0; FFT_SIZE];
        let mut out_im = vec![0.0; FFT_SIZE];
        for k in 0..FFT_SIZE {
            let ((xr, xi), (yr, yi)) = split(&re, &im, k);
            out_re[k] = xr * xr + xi * xi - (xr * yi - xi * yr);
            out_im[k] = xr * yr + xi * yi;
        }
        self.fft.inverse(&mut out_re, &mut out_im);
        out_re[0] *= 1.001;
        let filter = solve_toeplitz(&out_re[..TAPS], &out_im[..TAPS]);
        let (re, im) = self.fft.pair(played, &filter);
        for k in 0..FFT_SIZE {
            let ((xr, xi), (hr, hi)) = split(&re, &im, k);
            out_re[k] = xr * hr - xi * hi;
            out_im[k] = xr * hi + xi * hr;
        }
        self.fft.inverse(&mut out_re, &mut out_im);
        mic.iter()
            .zip(&out_re[TAPS..])
            .map(|(heard, echo)| heard - echo)
            .collect()
    }
}

/// Levinson recursion for a symmetric Toeplitz system with first row `r`.
fn solve_toeplitz(r: &[f64], y: &[f64]) -> Vec<f64> {
    let n = r.len();
    let mut x = vec![0.0; n];
    let mut a = vec![0.0; n];
    if r[0] <= 0.0 {
        return x;
    }
    a[0] = 1.0;
    let mut error = r[0];
    x[0] = y[0] / r[0];
    for m in 1..n {
        let sum: f64 = (0..m).map(|i| a[i] * r[m - i]).sum();
        let k = -sum / error;
        let (mut i, mut j) = (0, m);
        while i <= j {
            let (left, right) = (a[i], a[j]);
            a[i] = left + k * right;
            a[j] = right + k * left;
            i += 1;
            j -= 1;
        }
        error *= 1.0 - k * k;
        if error <= 0.0 {
            return x;
        }
        let predicted: f64 = (0..m).map(|i| x[i] * r[m - i]).sum();
        let step = (y[m] - predicted) / error;
        for i in 0..=m {
            x[i] += step * a[m - i];
        }
    }
    x
}

fn energy(samples: &[f64]) -> f64 {
    samples.iter().map(|v| v * v).sum()
}

fn rms(samples: &[f64]) -> f64 {
    (samples.iter().map(|v| v * v).sum::<f64>() / samples.len().max(1) as f64).sqrt()
}

/// The spectra of `a` and `b` at bin `k`, from the transform of `a + i b`.
fn split(re: &[f64], im: &[f64], k: usize) -> ((f64, f64), (f64, f64)) {
    let m = if k == 0 { 0 } else { re.len() - k };
    (
        ((re[k] + re[m]) / 2.0, (im[k] - im[m]) / 2.0),
        ((im[k] + im[m]) / 2.0, (re[m] - re[k]) / 2.0),
    )
}

/// Plain radix-2 transform, written out so that the Swift and Rust sidecars compute the same thing.
struct Fft {
    size: usize,
    /// (cos, sin) of 2 pi k / size for the first half turn.
    turns: Vec<(f64, f64)>,
}

impl Fft {
    fn new(size: usize) -> Self {
        let turns = (0..size / 2)
            .map(|k| {
                let angle = 2.0 * PI * k as f64 / size as f64;
                (angle.cos(), angle.sin())
            })
            .collect();
        Self { size, turns }
    }

    /// Transform of `a + i b`, zero-padded; `split` separates the two spectra.
    fn pair(&self, a: &[f64], b: &[f64]) -> (Vec<f64>, Vec<f64>) {
        let mut re = a.to_vec();
        let mut im = b.to_vec();
        re.resize(self.size, 0.0);
        im.resize(self.size, 0.0);
        self.transform(&mut re, &mut im);
        (re, im)
    }

    /// Swapping the parts turns the forward transform into the inverse.
    fn inverse(&self, re: &mut [f64], im: &mut [f64]) {
        self.transform(im, re);
        let scale = 1.0 / self.size as f64;
        for value in re.iter_mut().chain(im.iter_mut()) {
            *value *= scale;
        }
    }

    fn transform(&self, re: &mut [f64], im: &mut [f64]) {
        let mut j = 0;
        for i in 1..self.size {
            let mut bit = self.size >> 1;
            while j & bit != 0 {
                j ^= bit;
                bit >>= 1;
            }
            j |= bit;
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }
        let mut length = 2;
        while length <= self.size {
            let (half, step) = (length / 2, self.size / length);
            for base in (0..self.size).step_by(length) {
                for k in 0..half {
                    let (c, s) = self.turns[k * step];
                    let (p, q) = (base + k, base + k + half);
                    let r = re[q] * c + im[q] * s;
                    let i = im[q] * c - re[q] * s;
                    re[q] = re[p] - r;
                    im[q] = im[p] - i;
                    re[p] += r;
                    im[p] += i;
                }
            }
            length <<= 1;
        }
    }
}
