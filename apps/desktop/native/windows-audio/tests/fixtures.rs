//! Runs the vectors in `native/fixtures/*.json`. The Swift tests read the same files
//! (`macos-audio/Tests/LocalSTTTests/SharedFixturesTests.swift`), so the two copies of the logic cannot drift
//! apart without one of the suites going red (plan risk R9).
use cuelingo_audio::echo::{EchoGate, EchoReference, Verdict};
use cuelingo_audio::level::{Level, LevelMeter};
use cuelingo_audio::pcm;
use cuelingo_audio::segmenter::{Event, Segmenter};
use cuelingo_audio::vocabulary::VocabularyCorrector;
use serde_json::Value;
use std::path::PathBuf;
use std::sync::Arc;

fn fixture(name: &str) -> Value {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../fixtures")
        .join(name);
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

fn near(a: f64, b: f64, tolerance: f64) -> bool {
    (a - b).abs() <= tolerance
}

#[test]
fn vocabulary_vectors() {
    for case in fixture("vocabulary.json")["cases"].as_array().unwrap() {
        let terms: Vec<&str> = case["terms"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t.as_str().unwrap())
            .collect();
        let got = VocabularyCorrector::new(&terms).correct(case["input"].as_str().unwrap());
        assert_eq!(got, case["expected"].as_str().unwrap(), "{}", case["name"]);
    }
}

fn runs(value: &Value) -> Vec<i16> {
    value
        .as_array()
        .unwrap()
        .iter()
        .flat_map(|run| {
            let value = run[0].as_i64().unwrap() as i16;
            vec![value; run[1].as_u64().unwrap() as usize]
        })
        .collect()
}

#[test]
fn level_vectors() {
    let file = fixture("level.json");
    for case in file["levels"].as_array().unwrap() {
        let level = Level::of_i16(&runs(&case["runs"]));
        let name = &case["name"];
        assert!(
            near(f64::from(level.rms), case["rms"].as_f64().unwrap(), 0.001),
            "{name} rms"
        );
        assert!(
            near(f64::from(level.peak), case["peak"].as_f64().unwrap(), 0.001),
            "{name} peak"
        );
    }
    for case in file["meters"].as_array().unwrap() {
        let mut meter = LevelMeter::new(case["intervalMs"].as_i64().unwrap());
        for (i, step) in case["steps"].as_array().unwrap().iter().enumerate() {
            let report = meter.add(&runs(&step["runs"]), step["nowMs"].as_i64().unwrap());
            let name = &case["name"];
            assert_eq!(
                report.is_some(),
                step["report"].as_bool().unwrap(),
                "{name} step {i}"
            );
            if let (Some(report), Some(peak)) = (report, step["peak"].as_f64()) {
                assert!(
                    near(f64::from(report.peak), peak, 0.001),
                    "{name} step {i} peak"
                );
            }
        }
    }
}

#[test]
fn pcm_vectors() {
    for case in fixture("pcm.json")["cases"].as_array().unwrap() {
        let floats: Vec<f32> = case["floats"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_f64().unwrap() as f32)
            .collect();
        assert_eq!(
            pcm::base64(&floats),
            case["base64"].as_str().unwrap(),
            "{}",
            case["name"]
        );
    }
}

fn tone(ms: usize, amplitude: f64) -> Vec<i16> {
    (0..ms * 16)
        .map(|i| (amplitude * (i as f64 * 0.2).sin()) as i16)
        .collect()
}

/// Every event of a case as `{kind, startMs, endMs, samples}`.
fn segmenter_events(case: &Value) -> Vec<Value> {
    let mut segmenter = match case["maxUtteranceMs"].as_u64() {
        Some(ms) => Segmenter::with_max_utterance_ms(ms as usize),
        None => Segmenter::default(),
    };
    let cloud = |s: &mut Segmenter| {
        s.set_limits(
            pcm::MAX_UTTERANCE_MS,
            pcm::MIN_SPEECH_MS,
            Some(pcm::MIN_SILENCE_MS),
        )
    };
    if case["limits"] == "cloud" {
        cloud(&mut segmenter);
    }
    let mut events = Vec::new();
    for item in case["input"].as_array().unwrap() {
        let chunk = if let Some(ms) = item["tone"].as_u64() {
            tone(ms as usize, item["amplitude"].as_f64().unwrap())
        } else if let Some(ms) = item["silence"].as_u64() {
            vec![0i16; ms as usize * 16]
        } else {
            match item["limits"].as_str() {
                Some("cloud") => cloud(&mut segmenter),
                Some("default") => segmenter.set_limits(15_000, 250, None),
                other => panic!("unknown input item {other:?}"),
            }
            continue;
        };
        events.extend(segmenter.push(&chunk));
    }
    if case["flush"] == true {
        events.extend(segmenter.flush());
    }
    events
        .into_iter()
        .map(|event| {
            let (kind, u) = match event {
                Event::Partial(u) => ("partial", u),
                Event::Final(u) => ("final", u),
            };
            serde_json::json!({
                "kind": kind, "startMs": u.start_ms, "endMs": u.end_ms, "samples": u.samples.len(),
            })
        })
        .collect()
}

#[test]
fn segmenter_vectors() {
    for case in fixture("segmenter.json")["cases"].as_array().unwrap() {
        let expected = case["expected"]
            .as_array()
            .unwrap_or_else(|| panic!("{} has no expected", case["name"]));
        assert_eq!(&segmenter_events(case), expected, "{}", case["name"]);
    }
}

fn add_voice(into: &mut [f64], seed: u32, at_ms: usize, ms: usize, amplitude: f64) {
    let (mut state, mut y) = (seed, 0.0);
    for i in 0..ms * 16 {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        y = 0.7 * y + 0.3 * (f64::from(state) / 2_147_483_648.0 - 1.0);
        let beat = 0.6 + 0.4 * (2.0 * std::f64::consts::PI * 4.0 * i as f64 / 16_000.0).sin();
        if let Some(slot) = into.get_mut(at_ms * 16 + i) {
            *slot += amplitude * y * beat / 0.25;
        }
    }
}

fn add_voices(into: &mut [f64], voices: &Value) {
    for v in voices.as_array().unwrap() {
        let int = |key: &str| v[key].as_u64().unwrap() as usize;
        let amplitude = v["amplitude"].as_f64().unwrap();
        add_voice(into, int("seed") as u32, int("atMs"), int("ms"), amplitude);
    }
}

#[test]
fn echo_vectors() {
    for case in fixture("echo.json")["cases"].as_array().unwrap() {
        let from = case["mic"]["atMs"].as_u64().unwrap() as usize * 16;
        let count = case["mic"]["ms"].as_u64().unwrap() as usize * 16;
        let length = from + count + 8_000;
        let mut system = vec![0.0; length];
        add_voices(&mut system, &case["system"]);
        let mut mic = vec![0.0; length];
        if let Some(gain) = case["echo"]["gain"].as_f64() {
            let delay = case["echo"]["delayMs"].as_i64().unwrap() * 16;
            for (t, slot) in mic.iter_mut().enumerate() {
                let at = |shift: i64| {
                    usize::try_from(t as i64 - shift)
                        .ok()
                        .and_then(|i| system.get(i))
                        .copied()
                        .unwrap_or(0.0)
                };
                *slot = gain * at(delay) + 0.5 * gain * at(delay + 112);
            }
        }
        add_voices(&mut mic, &case["own"]);
        add_voice(&mut mic, 99, 0, length / 16, 0.001);

        let reference = Arc::new(EchoReference::default());
        let played: Vec<i16> = system.iter().map(|v| (v * 32767.0) as i16).collect();
        reference.append(&played, length as i64);
        let samples: Vec<f32> = mic[from..from + count].iter().map(|v| *v as f32).collect();
        let verdict = EchoGate::new(reference).judge(
            "a",
            &samples,
            from as i64,
            case["final"].as_bool().unwrap_or(true),
        );
        let expected = match case["expected"].as_str().unwrap() {
            "own" => Verdict::Own,
            "echo" => Verdict::Echo,
            "undecided" => Verdict::Undecided,
            other => panic!("unknown verdict {other}"),
        };
        assert_eq!(verdict, expected, "{}", case["name"]);
    }
}
