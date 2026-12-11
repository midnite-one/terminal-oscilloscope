# terminal-oscilloscope

A terminal-based oscilloscope with CRT phosphor physics, written in Nim. Zero dependencies — 200KB binary, just libc.

## Braille renderer (amber palette)

![braille demo](.assets/images/braille_demo.gif)

## Half-block renderer

![demo](.assets/images/demo.gif)

## Spectrometer mode (Braille)

![demo](.assets/images/braille_spectrum_demo.gif)

## Features

- **CRT boot/shutdown animations** — phosphor ramp, beam sweep, vertical collapse, dot fade
- **Y-T, X-Y, and spectrum modes** — waveform, Lissajous figures, or smoothed logarithmic FFT bars
- **Phosphor persistence** — beam bloom, decay trails, intensity-based shading
- **Two renderers** — half-block (`▀▄█`) or braille dots for 4× resolution
- **Live audio capture** — direct libav bindings via dlopen, zero install
- **Threaded audio** — 60fps rendering, audio capture on separate thread
- **6 CRT phosphor palettes** — green, amber, cyan, blue, white, red

## Install

Requires [Nim](https://nim-lang.org/) 2.x.

```bash
git clone https://github.com/rolandnsharp/terminal-oscilloscope.git
cd terminal-oscilloscope
```

**Half-block version** (chunky CRT look):
```bash
nim c -d:release --threads:on -o:osc src/osc.nim
./osc
```

**Braille version** (high-resolution dots):
```bash
nim c -d:release --threads:on -o:osc_braille src/osc_braille.nim
./osc_braille
```

**Install globally:**
```bash
sudo ln -s $(pwd)/osc /usr/local/bin/osc
```

## Controls

| Key | Action |
|-----|--------|
| `m` | Cycle Y-T / X-Y / FFT spectrum modes |
| `+` / `-` | Increase / decrease gain (amplitude) |
| `]` / `[` | Zoom in / out time axis |
| `q` | Quit (with CRT shutdown effect) |

## Configuration

Runtime options can be passed via CLI flags:

```bash
./osc --palette:amber --decay:0.92 --beam:0.6 --bloom:0.12
./osc --fps:120
./osc_braille --palette:green --hot:0.8 --warm:0.45 --cool:0.12
```

Available options:

| Option | Description | Default |
|--------|-------------|---------|
| `-p`, `--palette:NAME` | Palette name | `green` |
| `-d`, `--decay:FLOAT` | Phosphor persistence per frame | `0.85` |
| `--beam:FLOAT` | Beam impact intensity | `0.4` |
| `--bloom:FLOAT` | Horizontal glow spread | `0.08` |
| `--hot:FLOAT` | White-hot beam core threshold | `0.7` |
| `--warm:FLOAT` | Bright phosphor threshold | `0.4` |
| `--cool:FLOAT` | Dim persistence trail threshold | `0.15` |
| `--fps N` | Target render frame rate (1–240) | `60` |
| `--stream URL` | Read and decode audio from a URL (e.g. RTSP) using FFmpeg | system audio |
| `--list-inputs` | List local audio inputs and exit | |
| `--input ID` | Select a local input from `--list-inputs` | platform default |

`--fps` sets a target render rate; terminal throughput may limit the achieved rate. Spectrum analysis updates when new audio samples arrive, so increasing render FPS smooths display motion but does not increase the source's audio-sample rate.

Show help:

```bash
./osc --help
./osc_braille --help
```

### Palettes

| Name | Phosphor | Look |
|------|----------|------|
| `green` | P31 | classic oscilloscope |
| `amber` | P12 | warm retro terminal |
| `cyan` | P7 | Tektronix blue-green |
| `blue` | P11 | cool/modern |
| `white` | P4 | TV phosphor |
| `red` | P22-R | radar display |

## Audio

List local inputs, then select one by its ID:

```bash
./osc --list-inputs
./osc --input ID_FROM_LIST
```

On macOS, inputs are enumerated and captured through FFmpeg's AVFoundation backend (IDs are device indexes; without `--input`, device 0 is used). On Linux, PulseAudio/PipeWire sources are listed with `pactl`; if unavailable, ALSA capture devices are listed with `arecord`. Linux IDs include a `pulse:` or `alsa:` prefix. Selected-device capture requires the `ffmpeg` executable on both platforms. macOS may ask for microphone permission when capture starts.

To visualize a URL stream instead, install FFmpeg and pass its URL:

```bash
./osc --stream rtsp://127.0.0.1:554/tdaudio
./osc_braille --stream:rtsp://127.0.0.1:554/tdaudio
```

Stream audio is decoded and resampled to stereo 44.1 kHz PCM by `ffmpeg`. RTSP inputs use TCP transport. Without `--input` or `--stream`, Linux retains the existing default system-output monitor capture; macOS captures AVFoundation input 0.

## Pro-Tip: Fullscreen Terminal

My incentive was to run this on a [uConsole](https://www.clockworkpi.com/home-uconsole) during a (v)DJ set. Not because it's particularily useful, but because it looks great! 😍

To make this work, I use the following command for a [GNOME Terminal](https://github.com/GNOME/gnome-terminal):
```bash
gnome-terminal --full-screen --hide-menubar -- bash -lc \
  'cd /path/to/terminal-oscilloscope && exec ./osc --fps:60'
```

## Credits

- A fork of [rolandnsharp/terminal-oscilloscope](https://github.com/rolandnsharp/terminal-oscilloscope) ([LICENSE](LICENSE))
- CRT turn-on/off animations inspired by [AetherTune](https://github.com/nevermore23274/AetherTune).
