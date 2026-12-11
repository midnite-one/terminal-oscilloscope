## Oscilloscope state, sample buffers, and smoothed spectrum levels.

import math

const SpectrumBandCount* = 32
const SpectrumSize = 1024

type
  DisplayMode* = enum
    ModeYT       ## Time-domain: x=time, y=amplitude
    ModeXY       ## Lissajous:   x=left, y=right
    ModeSpectrum ## Logarithmic frequency bands

  Scope* = object
    mode*: DisplayMode
    samplesL*, samplesR*: seq[float]
    sampleCount*: int
    gain*: float
    timeDiv*: float
    spectrumLevels*: array[SpectrumBandCount, float]

proc initScope*(w, h: int): Scope =
  Scope(
    mode: ModeYT,
    samplesL: newSeq[float](4096),
    samplesR: newSeq[float](4096),
    sampleCount: 0,
    gain: 6.5,
    timeDiv: 3.4
  )

proc updateSpectrum*(scope: var Scope) =
  if scope.sampleCount < 2: return

  var real, imag: array[SpectrumSize, float]
  let inputCount = min(scope.sampleCount, SpectrumSize)
  let inputStart = scope.sampleCount - inputCount

  for i in 0..<inputCount:
    let sampleIdx = inputStart + i
    let mono = (scope.samplesL[sampleIdx] + scope.samplesR[sampleIdx]) * 0.5
    let window =
      0.5 * (1.0 - cos(2.0 * PI * i.float / (SpectrumSize - 1).float))
    real[i] = mono * window

  var j = 0
  for i in 1..<SpectrumSize:
    var bit = SpectrumSize shr 1
    while (j and bit) != 0:
      j = j xor bit
      bit = bit shr 1
    j = j xor bit
    if i < j:
      swap(real[i], real[j])

  var length = 2
  while length <= SpectrumSize:
    let angle = -2.0 * PI / length.float
    let rootReal = cos(angle)
    let rootImag = sin(angle)
    let half = length div 2

    for start in countup(0, SpectrumSize - 1, length):
      var twiddleReal = 1.0
      var twiddleImag = 0.0
      for offset in 0..<half:
        let even = start + offset
        let odd = even + half
        let oddReal = real[odd] * twiddleReal - imag[odd] * twiddleImag
        let oddImag = real[odd] * twiddleImag + imag[odd] * twiddleReal
        let evenReal = real[even]
        let evenImag = imag[even]

        real[even] = evenReal + oddReal
        imag[even] = evenImag + oddImag
        real[odd] = evenReal - oddReal
        imag[odd] = evenImag - oddImag

        let nextReal = twiddleReal * rootReal - twiddleImag * rootImag
        twiddleImag = twiddleReal * rootImag + twiddleImag * rootReal
        twiddleReal = nextReal

    length = length shl 1

  let maxBin = SpectrumSize div 2
  for band in 0..<SpectrumBandCount:
    let firstBin = max(
      1,
      int(pow(maxBin.float, band.float / SpectrumBandCount.float))
    )
    let nextBandEdge = pow(
      maxBin.float,
      (band + 1).float / SpectrumBandCount.float
    )
    let lastBin = min(maxBin + 1, max(firstBin + 1, int(nextBandEdge)))
    var peak = 0.0
    for bin in firstBin..<lastBin:
      let amplitude = sqrt(real[bin] * real[bin] + imag[bin] * imag[bin]) *
        (4.0 / SpectrumSize.float)
      peak = max(peak, amplitude)

    let decibels = 20.0 * log10(max(peak, 0.000001))
    let target = min(max((decibels + 55.0) / 55.0, 0.0), 1.0)
    if target > scope.spectrumLevels[band]:
      scope.spectrumLevels[band] +=
        (target - scope.spectrumLevels[band]) * 0.65

proc decaySpectrum*(scope: var Scope, factor: float) =
  for band in 0..<SpectrumBandCount:
    scope.spectrumLevels[band] *= factor

proc resize*(scope: var Scope, w, h: int) =
  discard  # scope doesn't depend on terminal size
