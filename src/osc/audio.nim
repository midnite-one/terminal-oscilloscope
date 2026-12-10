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

# ── Audio capture ────────────────────────────────────────────────────

type
  AudioCapture* = object
    fmtCtx: ptr AVFormatContext
    packet: ptr AVPacket
    streamIdx: cint
    streamProcess: Process
    streamFd: cint
    isStream: bool
    live*: bool

proc startStream(url: string): AudioCapture =
  var args = @[
    "-nostdin", "-loglevel", "quiet"
  ]
  let lowerUrl = url.toLowerAscii()
  if lowerUrl.startsWith("rtsp://") or lowerUrl.startsWith("rtsps://"):
    args.add("-rtsp_transport")
    args.add("tcp")
  args.add("-i")
  args.add(url)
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

  let process = startProcess("ffmpeg", args = args, options = {poUsePath})
  AudioCapture(
    streamProcess: process,
    streamFd: process.outputHandle().cint,
    isStream: true,
    live: true
  )

proc startAudio*(streamUrl: string = ""): AudioCapture =
  if streamUrl.len > 0:
    try:
      return startStream(streamUrl)
    except OSError as err:
      stderr.writeLine("Could not start FFmpeg: " & err.msg)
      return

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

  AudioCapture(fmtCtx: ctx, packet: pkt, streamIdx: idx, live: true)

proc requestStop*(cap: var AudioCapture) =
  if cap.isStream and cap.streamProcess != nil:
    try:
      if cap.streamProcess.running():
        cap.streamProcess.terminate()
    except OSError:
      discard

proc stop*(cap: var AudioCapture) =
  if cap.isStream:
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

  if cap.isStream:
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
