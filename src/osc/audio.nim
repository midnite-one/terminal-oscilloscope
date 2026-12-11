## Local capture uses runtime-loaded libav libraries; URL streams use FFmpeg.

import osproc, strutils, dynlib
import posix
import scope

# ── libav dynlib bindings ────────────────────────────────────────────

when defined(macosx):
  const
    avformatPattern = "libavformat(|.61|.60|.59).dylib"
    avdevicePattern = "libavdevice(|.61|.60|.59).dylib"
    avcodecPattern = "libavcodec(|.61|.60|.59).dylib"
else:
  const
    avformatPattern = "libavformat.so(|.61|.60|.59)"
    avdevicePattern = "libavdevice.so(|.61|.60|.59)"
    avcodecPattern = "libavcodec.so(|.61|.60|.59)"

type
  AVFormatContext = object  # opaque
  AVInputFormat = object    # opaque

  # AVPacket layout — must match FFmpeg 5.x/6.x/7.x:
  # buf(8), pts(8), dts(8), data(8), size(4), stream_index(4)
  AVPacket = object
    buf: pointer
    pts: int64
    dts: int64
    data: ptr UncheckedArray[uint8]
    size: cint
    stream_index: cint

  AvdeviceRegisterAllProc = proc() {.cdecl, gcsafe.}
  AvFindInputFormatProc = proc(name: cstring): ptr AVInputFormat {.cdecl, gcsafe.}
  AvformatOpenInputProc = proc(ctx: ptr ptr AVFormatContext, url: cstring,
    fmt: ptr AVInputFormat, options: pointer): cint {.cdecl, gcsafe.}
  AvformatFindStreamInfoProc = proc(ctx: ptr AVFormatContext,
    options: pointer): cint {.cdecl, gcsafe.}
  AvFindBestStreamProc = proc(ctx: ptr AVFormatContext, mediaType: cint,
    wanted: cint, related: cint, codec: pointer, flags: cint): cint {.cdecl, gcsafe.}
  AvReadFrameProc = proc(ctx: ptr AVFormatContext, pkt: ptr AVPacket): cint {.cdecl, gcsafe.}
  AvformatCloseInputProc = proc(ctx: ptr ptr AVFormatContext) {.cdecl, gcsafe.}
  AvPacketAllocProc = proc(): ptr AVPacket {.cdecl, gcsafe.}
  AvPacketUnrefProc = proc(pkt: ptr AVPacket) {.cdecl, gcsafe.}
  AvPacketFreeProc = proc(pkt: ptr ptr AVPacket) {.cdecl, gcsafe.}

const AVMEDIA_TYPE_AUDIO = 1.cint

var
  avdeviceLib, avformatLib, avcodecLib: LibHandle
  avdevice_register_all: AvdeviceRegisterAllProc
  av_find_input_format: AvFindInputFormatProc
  avformat_open_input: AvformatOpenInputProc
  avformat_find_stream_info: AvformatFindStreamInfoProc
  av_find_best_stream: AvFindBestStreamProc
  av_read_frame: AvReadFrameProc
  avformat_close_input: AvformatCloseInputProc
  av_packet_alloc: AvPacketAllocProc
  av_packet_unref: AvPacketUnrefProc
  av_packet_free: AvPacketFreeProc

proc loadAvLibraries(): bool =
  if avdeviceLib == nil:
    avdeviceLib = loadLibPattern(avdevicePattern)
  if avformatLib == nil:
    avformatLib = loadLibPattern(avformatPattern)
  if avcodecLib == nil:
    avcodecLib = loadLibPattern(avcodecPattern)
  if avdeviceLib == nil or avformatLib == nil or avcodecLib == nil:
    return false

  avdevice_register_all = cast[AvdeviceRegisterAllProc](
    symAddr(avdeviceLib, "avdevice_register_all")
  )
  av_find_input_format = cast[AvFindInputFormatProc](
    symAddr(avformatLib, "av_find_input_format")
  )
  avformat_open_input = cast[AvformatOpenInputProc](
    symAddr(avformatLib, "avformat_open_input")
  )
  avformat_find_stream_info = cast[AvformatFindStreamInfoProc](
    symAddr(avformatLib, "avformat_find_stream_info")
  )
  av_find_best_stream = cast[AvFindBestStreamProc](
    symAddr(avformatLib, "av_find_best_stream")
  )
  av_read_frame = cast[AvReadFrameProc](symAddr(avformatLib, "av_read_frame"))
  avformat_close_input = cast[AvformatCloseInputProc](
    symAddr(avformatLib, "avformat_close_input")
  )
  av_packet_alloc = cast[AvPacketAllocProc](symAddr(avcodecLib, "av_packet_alloc"))
  av_packet_unref = cast[AvPacketUnrefProc](symAddr(avcodecLib, "av_packet_unref"))
  av_packet_free = cast[AvPacketFreeProc](symAddr(avcodecLib, "av_packet_free"))

  avdevice_register_all != nil and av_find_input_format != nil and
    avformat_open_input != nil and avformat_find_stream_info != nil and
    av_find_best_stream != nil and av_read_frame != nil and
    avformat_close_input != nil and av_packet_alloc != nil and
    av_packet_unref != nil and av_packet_free != nil

# ── Monitor source detection ─────────────────────────────────────────

proc findMonitorSource(): string =
  try:
    let inspect = execProcess("wpctl",
      args = ["inspect", "@DEFAULT_AUDIO_SINK@"],
      options = {poUsePath, poStdErrToStdOut})
    for line in inspect.splitLines():
      if "node.name" in line:
        let eq = line.find("=")
        if eq >= 0:
          return line[eq+1..^1].strip().strip(chars = {'"', ' '}) & ".monitor"
  except: discard
  ""

# ── Device discovery ──────────────────────────────────────────────────

type AudioInput* = object
  id*: string
  name*: string

when defined(macosx):
  proc listAvfoundationInputs(): seq[AudioInput] =
    try:
      let output = execProcess(
        "ffmpeg",
        args = ["-hide_banner", "-f", "avfoundation", "-list_devices", "true", "-i", ""],
        options = {poUsePath, poStdErrToStdOut}
      )
      var inAudioDevices = false
      for line in output.splitLines():
        if "AVFoundation audio devices:" in line:
          inAudioDevices = true
        elif "AVFoundation video devices:" in line:
          inAudioDevices = false
        elif inAudioDevices:
          let marker = line.rfind("] [")
          if marker < 0: continue
          let open = marker + 2
          let close = line.find("]", open + 1)
          if close < 0: continue
          try:
            let id = parseInt(line[open + 1..<close])
            result.add(AudioInput(
              id: $id,
              name: line[close + 1..^1].strip()
            ))
          except ValueError:
            discard
    except OSError as err:
      stderr.writeLine("Could not list AVFoundation inputs: " & err.msg)

elif defined(linux):
  proc listPulseInputs(): seq[AudioInput] =
    try:
      let output = execProcess(
        "pactl",
        args = ["list", "sources"],
        options = {poUsePath, poStdErrToStdOut}
      )
      var id = ""
      var name = ""
      for line in output.splitLines():
        let field = line.strip()
        if field.startsWith("Name: "):
          if id.len > 0:
            result.add(AudioInput(id: "pulse:" & id, name: name))
          id = field[6..^1].strip()
          name = id
        elif field.startsWith("Description: ") and id.len > 0:
          name = field[13..^1].strip()
      if id.len > 0:
        result.add(AudioInput(id: "pulse:" & id, name: name))
    except OSError:
      discard

  proc listAlsaInputs(): seq[AudioInput] =
    try:
      let output = execProcess(
        "arecord",
        args = ["-L"],
        options = {poUsePath, poStdErrToStdOut}
      )
      for line in output.splitLines():
        if line.len == 0 or line[0] in {' ', '\t'}: continue
        let id = line.strip()
        if id.len > 0 and id != "null":
          result.add(AudioInput(id: "alsa:" & id, name: id))
    except OSError:
      discard

proc listAudioInputs*(): seq[AudioInput] =
  when defined(macosx):
    result = listAvfoundationInputs()
  elif defined(linux):
    result = listPulseInputs()
    if result.len == 0:
      result = listAlsaInputs()

proc printAudioInputs*() =
  let inputs = listAudioInputs()
  if inputs.len == 0:
    echo "No audio inputs found. Check FFmpeg and your audio system."
    return

  echo "Available audio inputs (select with --input ID):"
  for input in inputs:
    echo "  " & input.id & "  " & input.name

# ── Audio capture ────────────────────────────────────────────────────

type
  AudioCapture* = object
    fmtCtx: ptr AVFormatContext
    packet: ptr AVPacket
    streamIdx: cint
    streamProcess: Process
    streamFd: cint
    usesProcess: bool
    live*: bool

proc startFfmpegCapture(args: seq[string]): AudioCapture =
  try:
    let process = startProcess("ffmpeg", args = args, options = {poUsePath})
    result = AudioCapture(
      streamProcess: process,
      streamFd: process.outputHandle().cint,
      usesProcess: true,
      live: true
    )
  except OSError as err:
    stderr.writeLine("Could not start FFmpeg: " & err.msg)

proc appendPcmOutput(args: var seq[string]) =
  args.add("-vn")
  args.add("-ac")
  args.add("2")
  args.add("-ar")
  args.add("44100")
  args.add("-acodec")
  args.add("pcm_s16le")
  args.add("-f")
  args.add("s16le")
  args.add("pipe:1")

proc startStream(url: string): AudioCapture =
  var args = @["-nostdin", "-loglevel", "quiet"]
  let lowerUrl = url.toLowerAscii()
  if lowerUrl.startsWith("rtsp://") or lowerUrl.startsWith("rtsps://"):
    args.add("-rtsp_transport")
    args.add("tcp")
  args.add("-i")
  args.add(url)
  args.appendPcmOutput()
  startFfmpegCapture(args)

proc startDeviceInput(inputId: string): AudioCapture =
  when defined(macosx):
    let device = if inputId.len == 0: "0" else: inputId
    var args = @["-nostdin", "-loglevel", "quiet", "-f", "avfoundation"]
    args.add("-i")
    args.add(":" & device)
    args.appendPcmOutput()
    startFfmpegCapture(args)
  elif defined(linux):
    var format = "pulse"
    var device = inputId
    if device.startsWith("pulse:"):
      device = device[6..^1]
    elif device.startsWith("alsa:"):
      format = "alsa"
      device = device[5..^1]
    var args = @["-nostdin", "-loglevel", "quiet", "-f", format]
    args.add("-i")
    args.add(device)
    args.appendPcmOutput()
    startFfmpegCapture(args)
  else:
    stderr.writeLine("Audio input selection is supported on macOS and Linux.")

proc startAudio*(streamUrl: string = "", inputId: string = ""): AudioCapture =
  if streamUrl.len > 0:
    return startStream(streamUrl)

  when defined(macosx):
    return startDeviceInput(if inputId.len == 0: "0" else: inputId)
  elif defined(linux):
    if inputId.len > 0:
      return startDeviceInput(inputId)

    let monitor = findMonitorSource()
    if monitor.len == 0: return

    if not loadAvLibraries(): return
    avdevice_register_all()

    let fmt = av_find_input_format("pulse")
    if fmt == nil: return

    var ctx: ptr AVFormatContext = nil
    if avformat_open_input(addr ctx, monitor.cstring, fmt, nil) < 0: return
    if avformat_find_stream_info(ctx, nil) < 0:
      avformat_close_input(addr ctx)
      return

    let idx = av_find_best_stream(ctx, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
    if idx < 0:
      avformat_close_input(addr ctx)
      return

    let pkt = av_packet_alloc()
    if pkt == nil:
      avformat_close_input(addr ctx)
      return

    result = AudioCapture(fmtCtx: ctx, packet: pkt, streamIdx: idx, live: true)
  elif inputId.len > 0:
    stderr.writeLine("Audio input selection is supported on macOS and Linux.")

proc requestStop*(cap: var AudioCapture) =
  if cap.usesProcess and cap.streamProcess != nil:
    try:
      if cap.streamProcess.running():
        cap.streamProcess.terminate()
    except OSError:
      discard

proc stop*(cap: var AudioCapture) =
  if cap.usesProcess:
    if cap.streamProcess != nil:
      cap.streamProcess.close()
      cap.streamProcess = nil
  elif cap.live:
    if cap.packet != nil: av_packet_free(addr cap.packet)
    if cap.fmtCtx != nil: avformat_close_input(addr cap.fmtCtx)
  cap.live = false

proc sourceLabel*(cap: AudioCapture): string =
  if cap.live: "LIVE" else: "NO SIGNAL"

proc readSamples*(cap: var AudioCapture, scope: var Scope) =
  if not cap.live: return

  const frameSize = 4  # 2ch × 16-bit

  if cap.usesProcess:
    var pcm: array[1024 * frameSize, uint8]
    var bytesRead = 0
    while bytesRead < pcm.len:
      let count = posix.read(
        cap.streamFd,
        addr pcm[bytesRead],
        pcm.len - bytesRead
      )
      if count <= 0:
        break
      bytesRead += count

    let frames = bytesRead div frameSize
    for i in 0..<frames:
      let off = i * frameSize
      let left = cast[int16]((pcm[off + 1].uint16 shl 8) or pcm[off].uint16)
      let right = cast[int16]((pcm[off + 3].uint16 shl 8) or pcm[off + 2].uint16)
      scope.samplesL[i] = left.float / 32768.0
      scope.samplesR[i] = right.float / 32768.0
    scope.sampleCount = frames
    return

  let ret = av_read_frame(cap.fmtCtx, cap.packet)
  if ret < 0:
    scope.sampleCount = 0
    return

  if cap.packet.stream_index != cap.streamIdx:
    av_packet_unref(cap.packet)
    scope.sampleCount = 0
    return

  let data = cap.packet.data
  let frames = min(cap.packet.size div frameSize, scope.samplesL.len.cint)

  for i in 0..<frames:
    let off = i * frameSize
    let left = cast[int16]((data[off + 1].uint16 shl 8) or data[off].uint16)
    let right = cast[int16]((data[off + 3].uint16 shl 8) or data[off + 2].uint16)
    scope.samplesL[i] = left.float / 32768.0
    scope.samplesR[i] = right.float / 32768.0

  scope.sampleCount = frames
  av_packet_unref(cap.packet)
