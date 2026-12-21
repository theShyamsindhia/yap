import AudioToolbox
import Darwin

/// Encodes audio to AAC in a file that is already open.
///
/// `AVAudioFile` and `ExtAudioFileCreateWithURL` only take a path, and open it themselves: a file
/// created privately has to be closed and found again by name, and something else can be under
/// that name by then. Here CoreAudio reads and writes through callbacks on the caller's
/// descriptor, so no path is involved at all.
enum FileDescriptorAACEncoder {
    /// Writes 16 kHz mono samples to `fd` as an AAC-LC `.m4a`. `fd` must be an empty regular file
    /// open for reading and writing, and anything else is refused before CoreAudio sees it. It is
    /// left open, and is the caller's to close. False when any of it failed, in which case what
    /// is in the file is not a usable clip.
    static func encode(
        samples16k: [Float], to fd: Int32, bitRate: UInt32 = UInt32(MeetingStorageTier.compactBitRate)
    ) -> Bool {
        var info = stat()
        guard !samples16k.isEmpty, fcntl(fd, F_GETFL) & O_ACCMODE == O_RDWR,
              retrying({ fstat(fd, &info) }) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 0
        else { return false }
        // CoreAudio is handed a pointer to `io`. Everything that could use it is closed before
        // `write` returns, on every path, so the pointer never outlives this scope.
        var io = IO(fd: fd)
        let encoded = withUnsafeMutablePointer(to: &io) { write(samples16k, through: $0, bitRate: bitRate) }
        return encoded && !io.failed && retrying({ fstat(fd, &info) }) == 0 && info.st_size > 256
    }

    /// What the callbacks work on. `failed` remembers an error CoreAudio might not pass on.
    struct IO {
        let fd: Int32
        var failed = false
    }

    private static func write(_ samples: [Float], through io: UnsafeMutablePointer<IO>, bitRate: UInt32) -> Bool {
        var aac = AudioStreamBasicDescription()
        aac.mFormatID = kAudioFormatMPEG4AAC
        aac.mSampleRate = 16_000
        aac.mChannelsPerFrame = 1
        var aacSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &aacSize, &aac) == noErr else {
            return false
        }

        var created: AudioFileID?
        guard AudioFileInitializeWithCallbacks(
            io, readProc, writeProc, getSizeProc, setSizeProc, kAudioFileM4AType, &aac, [], &created) == noErr,
            let file = created
        else { return false }
        let encoded = encode(samples, into: file, bitRate: bitRate)
        // Closing writes the tables that make the file playable, so it has to succeed as well.
        let closed = AudioFileClose(file) == noErr
        return encoded && closed
    }

    /// Runs the samples through an encoder on top of `file`, which stays open.
    private static func encode(_ samples: [Float], into file: AudioFileID, bitRate: UInt32) -> Bool {
        var wrapped: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file, true, &wrapped) == noErr, let encoder = wrapped else { return false }
        let written = configure(encoder, bitRate: bitRate) && write(samples, to: encoder)
        // Disposing flushes the last packets. It does not close a file it was only wrapped around.
        let flushed = ExtAudioFileDispose(encoder) == noErr
        return written && flushed
    }

    private static func configure(_ encoder: ExtAudioFileRef, bitRate: UInt32) -> Bool {
        let sampleBytes = UInt32(MemoryLayout<Float>.size)
        var pcm = AudioStreamBasicDescription(
            mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: sampleBytes, mFramesPerPacket: 1,
            mBytesPerFrame: sampleBytes, mChannelsPerFrame: 1, mBitsPerChannel: sampleBytes * 8, mReserved: 0)
        guard ExtAudioFileSetProperty(
            encoder, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &pcm) == noErr
        else { return false }

        // The converter belongs to `encoder`; it is only borrowed here to set the bit rate.
        var converter: AudioConverterRef?
        var converterSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(
            encoder, kExtAudioFileProperty_AudioConverter, &converterSize, &converter) == noErr,
            let converter
        else { return false }
        var rate = bitRate
        guard AudioConverterSetProperty(
            converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &rate) == noErr
        else { return false }
        // A null configuration tells `encoder` that its converter was changed behind its back.
        var changed: UnsafeRawPointer?
        return ExtAudioFileSetProperty(
            encoder, kExtAudioFileProperty_ConverterConfig,
            UInt32(MemoryLayout<UnsafeRawPointer?>.size), &changed) == noErr
    }

    private static func write(_ samples: [Float], to encoder: ExtAudioFileRef) -> Bool {
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return false }
            var offset = 0
            while offset < source.count {
                let frames = min(65_536, source.count - offset)
                // Only read from, though the buffer list has no way to say so.
                var buffers = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                        mData: UnsafeMutableRawPointer(mutating: base + offset)))
                guard ExtAudioFileWrite(encoder, UInt32(frames), &buffers) == noErr else { return false }
                offset += frames
            }
            return true
        }
    }

    // MARK: - Callbacks

    /// Whether `count` bytes from `position` all lie at offsets a file can have. Once this holds,
    /// adding anything up to `count` to `position` cannot overflow.
    private static func isValid(position: Int64, count: UInt32) -> Bool {
        position >= 0 && !position.addingReportingOverflow(Int64(count)).overflow
    }

    /// Makes a system call again for as long as a signal interrupts it.
    private static func retrying(_ call: () -> Int32) -> Int32 {
        var result = call()
        while result == -1, errno == EINTR { result = call() }
        return result
    }

    static let readProc: AudioFile_ReadProc = { context, position, count, buffer, actual in
        let io = context.assumingMemoryBound(to: IO.self)
        guard isValid(position: position, count: count) else {
            io.pointee.failed = true
            actual.pointee = 0
            return kAudioFilePositionError
        }
        var done = 0
        while done < Int(count) {
            let n = pread(io.pointee.fd, buffer + done, Int(count) - done, position + Int64(done))
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else {
                io.pointee.failed = true
                actual.pointee = UInt32(done)
                return kAudioFileUnspecifiedError
            }
            if n == 0 { break }  // the end of the file: a short read, not an error
            done += n
        }
        actual.pointee = UInt32(done)
        return noErr
    }

    static let writeProc: AudioFile_WriteProc = { context, position, count, buffer, actual in
        let io = context.assumingMemoryBound(to: IO.self)
        guard isValid(position: position, count: count) else {
            io.pointee.failed = true
            actual.pointee = 0
            return kAudioFilePositionError
        }
        var done = 0
        while done < Int(count) {
            let n = pwrite(io.pointee.fd, buffer + done, Int(count) - done, position + Int64(done))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else {
                io.pointee.failed = true
                actual.pointee = UInt32(done)
                return kAudioFileUnspecifiedError
            }
            done += n
        }
        actual.pointee = UInt32(done)
        return noErr
    }

    private static let getSizeProc: AudioFile_GetSizeProc = { context in
        let io = context.assumingMemoryBound(to: IO.self)
        var info = stat()
        guard retrying({ fstat(io.pointee.fd, &info) }) == 0 else {
            io.pointee.failed = true
            return 0
        }
        return info.st_size
    }

    static let setSizeProc: AudioFile_SetSizeProc = { context, size in
        let io = context.assumingMemoryBound(to: IO.self)
        guard size >= 0 else {
            io.pointee.failed = true
            return kAudioFilePositionError
        }
        guard retrying({ ftruncate(io.pointee.fd, size) }) == 0 else {
            io.pointee.failed = true
            return kAudioFileUnspecifiedError
        }
        return noErr
    }
}
