// Native-rate, single-pass observations. Retain summaries, never a whole song.
use crate::dsp::Fft;
use serde_json::{json, Value};
const LIMIT: usize = 128;
#[derive(Default)]
struct Bin {
    frame: u64,
    energy: f64,
    bands: [f64; 8],
    nonzero: [u64; 2],
    coarse: [u64; 2],
    grid: [u64; 25],
}
pub(super) struct Sampler {
    rate: u32,
    ch: usize,
    n: usize,
    fft: Fft,
    integer: bool,
    bytes: u64,
    start: u64,
    spacing: u64,
    block: Vec<u8>,
    samples: Vec<f32>,
    powers: Vec<f32>,
    kept: Vec<Bin>,
}
pub(super) struct Findings {
    pub spec: Value,
    pub depth: Value,
    pub summary: String,
    pub reason: &'static str,
    pub insufficient: bool,
    pub wrapped: bool,
    pub grid: usize,
}
impl Sampler {
    pub fn new(rate: u32, ch: usize, integer: bool) -> Self {
        let n = if rate > 96000 {
            8192
        } else if rate > 48000 {
            4096
        } else {
            2048
        };
        Self {
            rate,
            ch,
            n,
            fft: Fft::new(n),
            integer,
            bytes: 0,
            start: 0,
            spacing: (rate as u64 / 4).max(n as u64 * 4 / 3 + 1),
            block: Vec::with_capacity(n * ch * 8),
            samples: vec![0.0; n],
            powers: vec![0.0; n / 2 + 1],
            kept: Vec::with_capacity(LIMIT),
        }
    }
    pub fn push(&mut self, mut data: &[u8]) {
        let width = (self.ch * 8) as u64;
        while !data.is_empty() {
            if self.bytes < self.start * width {
                let skip = (self.start * width - self.bytes).min(data.len() as u64);
                data = &data[skip as usize..];
                self.bytes += skip;
                continue;
            }
            let count = data.len().min(self.n * width as usize - self.block.len());
            self.block.extend_from_slice(&data[..count]);
            self.bytes += count as u64;
            data = &data[count..];
            if self.block.len() == self.n * width as usize {
                let bin = self.measure();
                self.block.clear();
                self.kept.push(bin);
                if self.kept.len() == LIMIT {
                    let mut i = 0;
                    self.kept.retain(|_| {
                        i += 1;
                        i % 2 == 1
                    });
                    self.spacing *= 2;
                }
                // A small deterministic offset reduces alignment with repeated beats.
                let index = self.kept.len() as u64;
                let wobble = (index * 37 % 97) * self.spacing / 388;
                self.start = index * self.spacing + wobble;
            }
        }
    }
    fn measure(&mut self) -> Bin {
        let mut b = Bin {
            frame: self.start,
            ..Default::default()
        };
        for channel in 0..self.ch {
            for (slot, frame) in self.samples.iter_mut().zip(self.block.chunks_exact(self.ch * 8)) {
                let v = f64::from_le_bytes(frame[channel * 8..channel * 8 + 8].try_into().unwrap());
                *slot = v as f32;
                // Represent integer PCM on its signed 32-bit lattice. Ignore digital zeros.
                if self.integer && v != 0.0 {
                    let q = (v * 2147483648.).round() as i64;
                    let bits = 31usize
                        .saturating_sub(q.trailing_zeros() as usize)
                        .clamp(1, 24);
                    b.nonzero[channel] += 1;
                    b.grid[bits] += 1;
                    if bits <= 17 {
                        b.coarse[channel] += 1
                    }
                }
            }
            // Sum channel powers, never sum the waveforms (opposite polarities cancel).
            self.fft.power_spectrum_into(&self.samples, &mut self.powers);
            for (k, power) in self.powers.iter().copied().enumerate().skip(1) {
                let hz = k as f64 * self.rate as f64 / self.n as f64;
                let power = power as f64;
                b.energy += power;
                if (14000.0..22000.0).contains(&hz) {
                    let frac = hz % 1000.;
                    if (120.0..880.0).contains(&frac) {
                        b.bands[((hz - 14000.) / 1000.) as usize] += power
                    }
                }
            }
        }
        b
    }
    pub fn finish(self, total: u64, declared: Option<u32>) -> Findings {
        let mut stages = Vec::new();
        let mut active = 0;
        let mut quiet = 0;
        let mut hist = [0u64; 25];
        let mut coarse_thirds = 0;
        let mut coarse_count = 0;
        let mut fine_count = 0;
        let mut drops = Vec::new();
        let mut labels = Vec::new();
        let mut measurable = 0;
        let mut hf = Vec::new();
        let mut channels_observed = [false; 2];
        for index in 0..3 {
            let mut sum = [0.; 8];
            let mut count = 0;
            let mut seen = 0;
            let mut nz = [0u64; 2];
            let mut aligned = [0u64; 2];
            for b in &self.kept {
                if ((b.frame + self.n as u64 / 2) * 3 / total).min(2) != index {
                    continue;
                }
                seen += 1;
                if !b.energy.is_finite() || b.energy <= 1e-10 {
                    quiet += 1;
                    continue;
                }
                count += 1;
                active += 1;
                for (i, v) in sum.iter_mut().enumerate() {
                    *v += b.bands[i] / b.energy
                }
                for c in 0..self.ch {
                    nz[c] += b.nonzero[c];
                    aligned[c] += b.coarse[c]
                }
                for (i, v) in hist.iter_mut().enumerate() {
                    *v += b.grid[i]
                }
            }
            let mut cutoff = None;
            let mut hf_db = None;
            let label = if count < 2 {
                "不足".to_owned()
            } else if self.rate < 44100 {
                "带宽受限".into()
            } else {
                for v in &mut sum {
                    *v /= count as f64
                }
                for i in 1..6 {
                    if sum[i - 1] > 1e-7
                        && sum[i] < sum[i - 1] * 1e-4
                        && sum[i..].iter().sum::<f64>() < sum[i - 1] * 1e-3
                    {
                        cutoff = Some(14000 + i * 1000);
                        break;
                    }
                }
                let power = sum.iter().sum::<f64>();
                let level = 10. * power.max(1e-14).log10();
                hf_db = Some(level);
                hf.push(level);
                if let Some(hz) = cutoff {
                    measurable += 1;
                    drops.push(hz);
                    format!("约 {} kHz 下降", hz / 1000)
                } else if power < 1e-7 {
                    "高频弱".into()
                } else {
                    measurable += 1;
                    "未见陡降".into()
                }
            };
            let before = coarse_count;
            for c in 0..self.ch {
                if count >= 2 && nz[c] >= 1024 {
                    channels_observed[c] = true;
                    if aligned[c] * 10000 >= nz[c] * 9999 {
                        coarse_count += 1
                    } else {
                        fine_count += 1
                    }
                }
            }
            if coarse_count > before {
                coarse_thirds += 1
            }
            labels.push(label.clone());
            stages.push(json!({"third":index+1,"sampled":seen,"active":count,"observed":label,"drop_hz":cutoff,"high_band_db_relative":hf_db,"nonzero":&nz[..self.ch],"aligned_to_2_pow_minus17":&aligned[..self.ch]}));
        }
        let seconds = total as f64 / self.rate as f64;
        let short = seconds < 1.0 || active < 3;
        let insufficient = short || self.rate < 44100 || measurable < 2;
        let depth_ok = !short && self.integer && declared.is_some_and(|d| d > 0 && d <= 24);
        let wrapped = depth_ok
            && declared == Some(24)
            && coarse_thirds >= 2
            && fine_count == 0
            && channels_observed[..self.ch].iter().all(|b| *b);
        let mixed = depth_ok && declared == Some(24) && coarse_count > 0 && fine_count > 0;
        let checked = hist.iter().sum::<u64>();
        let mut cum = 0;
        let grid = if depth_ok && checked >= 2048 {
            (1..=24)
                .find(|&i| {
                    cum += hist[i];
                    cum * 10000 >= checked * 9999
                })
                .unwrap_or(0)
        } else {
            0
        };
        let first_drop = drops.first().copied();
        let changed = hf.len() >= 2
            && hf.iter().copied().fold(f64::NEG_INFINITY, f64::max)
                - hf.iter().copied().fold(f64::INFINITY, f64::min)
                > 18.;
        let summary = if short {
            "静音或有效样本不足".into()
        } else if self.rate < 44100 {
            "原采样率较低，带宽受限".into()
        } else {
            format!("前 / 中 / 后：{}", labels.join(" · "))
        };
        let reason = if short {
            "有效片段不足，不推断来源"
        } else if self.rate < 44100 {
            "采样率限制高频比较"
        } else if mixed {
            "分段或声道的样本网格不一致，不能概括整曲位深"
        } else if !drops.is_empty() {
            "频带陡降也可能来自低通或母带处理，不能据此推断转码"
        } else if changed {
            "分段高频占比变化明显，编曲也会影响频谱"
        } else if measurable == 0 {
            "高频证据不足，不能判断来源"
        } else if measurable < 3 {
            "仅部分时段有足够证据，不代表全曲"
        } else {
            "仅为抽样观察，不能证明音源真伪"
        };
        let spec = json!({"analysis":"native_rate_three_thirds_v1","source_authenticity":"unknown","state":if short{"insufficient_samples"}else if insufficient{"limited"}else{"measured"},"fft_size":self.n,"frames":self.kept.len(),"active":active,"quiet":quiet,"strong_bandwidth_drop_hz":first_drop,"high_band_change":changed,"segments":stages});
        let depth = if self.integer {
            json!({"declared_bits":declared,"grid_bits":grid,"samples_checked":checked,"plausible_wrap":wrapped,"mixed":mixed,"coarse_thirds":coarse_thirds,"coarse_segments_channels":coarse_count,"fine_segments_channels":fine_count})
        } else {
            Value::Null
        };
        Findings {
            spec,
            depth,
            summary,
            reason,
            insufficient,
            wrapped,
            grid,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn feed(rate: u32, data: &[u8], step: usize) -> Findings {
        let mut s = Sampler::new(rate, 2, true);
        for bytes in data.chunks(step) {
            s.push(bytes)
        }
        s.finish((data.len() / 16) as u64, Some(24))
    }
    #[test]
    fn byte_boundaries() {
        let v: Vec<_> = (0..220500)
            .flat_map(|i| {
                let x = ((i * 1777 % 59999) - 30000) as f64 / 32768.;
                x.to_le_bytes().into_iter().chain((-x).to_le_bytes())
            })
            .collect();
        let a = feed(44100, &v, 8192);
        assert!(a.wrapped);
        assert_eq!(a.grid, 15);
        for step in [5, 119, 15553] {
            let b = feed(44100, &v, step);
            assert_eq!(a.spec, b.spec);
            assert_eq!(a.depth, b.depth)
        }
    }
    #[test]
    fn one_active_third_in_two_channels_never_counts_twice() {
        let v: Vec<_> = (0..44100 * 6)
            .flat_map(|i| {
                let x = if i < 44100 * 2 {
                    ((i * 1777 % 59999) - 30000) as f64 / 32768.
                } else {
                    0.
                };
                x.to_le_bytes().into_iter().chain((-x).to_le_bytes())
            })
            .collect();
        let a = feed(44100, &v, 8192);
        assert_eq!(a.depth["coarse_thirds"], 1);
        assert!(!a.wrapped);
        assert!(a.insufficient)
    }
    #[test]
    fn thinning_preserves_timeline() {
        let mut s = Sampler::new(8000, 1, true);
        let buf = [0u8; 64000];
        for _ in 0..720 {
            s.push(&buf);
            assert!(s.kept.len() <= LIMIT)
        }
        let r = s.finish(720 * 8000, None);
        assert!(r.insufficient);
        for third in r.spec["segments"].as_array().unwrap() {
            assert!(third["sampled"].as_u64().unwrap() >= 15)
        }
    }
    #[test]
    fn very_short_is_not_a_depth_verdict() {
        let v = vec![0; 32000];
        let a = feed(192000, &v, 137);
        assert!(a.insufficient);
        assert!(!a.wrapped)
    }
}
