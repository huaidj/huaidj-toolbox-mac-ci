using System.Buffers.Binary;
using System.Text;

namespace MixtapeNcmConverter;

internal sealed record OutputFacts(
    string Container,
    int SampleRate,
    int? BitsPerSample,
    int Channels,
    long? Frames,
    double? Duration);

/// <summary>
/// Read-only post-encode probe. It runs on the actual bytes that will be
/// published, not on the encoder arguments, so a silent ffmpeg fallback
/// (for example a 96 kHz AAC file) is caught before the report says "成功".
/// </summary>
internal static class OutputProbe
{
    internal static OutputFacts? TryRead(string path)
    {
        var extension = Path.GetExtension(path).ToLowerInvariant();
        if (extension is ".wav" or ".flac" or ".mp3")
        {
            var facts = AudioProbe.Read(path);
            var container = extension switch { ".wav" => "WAV", ".flac" => "FLAC", _ => "MP3" };
            return new OutputFacts(container, facts.SampleRate, facts.BitsPerSample, facts.Channels, null, null);
        }
        return extension switch
        {
            ".aif" or ".aiff" => ReadAiff(path),
            ".m4a" => ReadM4a(path),
            ".aac" => ReadAac(path),
            _ => null,
        };
    }

    private static OutputFacts ReadAiff(string path)
    {
        using var stream = File.OpenRead(path);
        Span<byte> header = stackalloc byte[12];
        stream.ReadExactly(header);
        if (!header[..4].SequenceEqual("FORM"u8) ||
            !(header[8..12].SequenceEqual("AIFF"u8) || header[8..12].SequenceEqual("AIFC"u8)))
            throw new InvalidDataException("AIFF FORM 头无效");
        var formSize = BinaryPrimitives.ReadUInt32BigEndian(header[4..8]);
        if ((long)formSize + 8 != stream.Length)
            throw new InvalidDataException("AIFF FORM 声明长度与文件不符");
        var isAifc = header[8..12].SequenceEqual("AIFC"u8);

        var pos = 12L;
        var channels = 0;
        var bits = 0;
        long frames = 0;
        var rate = 0.0;
        var hasComm = false;
        Span<byte> chunk = stackalloc byte[8];
        while (pos + 8 <= stream.Length)
        {
            stream.Position = pos;
            stream.ReadExactly(chunk);
            var id = Encoding.ASCII.GetString(chunk[..4]);
            var size = BinaryPrimitives.ReadUInt32BigEndian(chunk[4..8]);
            var start = pos + 8;
            if (size > stream.Length - start)
                throw new InvalidDataException("AIFF chunk 长度异常");

            if (id == "COMM")
            {
                if (size < 18) throw new InvalidDataException("AIFF COMM 长度异常");
                var body = new byte[size];
                stream.ReadExactly(body);
                channels = BinaryPrimitives.ReadUInt16BigEndian(body.AsSpan(0, 2));
                frames = BinaryPrimitives.ReadUInt32BigEndian(body.AsSpan(2, 4));
                bits = BinaryPrimitives.ReadUInt16BigEndian(body.AsSpan(6, 2));
                rate = Extended80(body.AsSpan(8, 10));
                if (isAifc)
                {
                    if (size < 22) throw new InvalidDataException("AIFC COMM 长度异常");
                    var compression = Encoding.ASCII.GetString(body, 18, 4);
                    if (compression is not ("NONE" or "twos"))
                        throw new InvalidDataException($"AIFC 压缩格式 {compression} 未验证；请转换为 AIFF/WAV");
                }
                hasComm = true;
            }
            else if (id == "SSND")
            {
                if (hasComm)
                {
                    if (size < 8) throw new InvalidDataException("AIFF SSND 长度异常");
                    var expected = frames * channels * (bits / 8);
                    if (size - 8 != expected)
                        throw new InvalidDataException("AIFF SSND 长度与 COMM 不一致");
                }
            }
            pos = start + size + (size & 1);
        }
        if (!hasComm) throw new InvalidDataException("AIFF 缺少 COMM chunk");
        if (rate <= 0 || channels == 0 || bits == 0)
            throw new InvalidDataException("AIFF 规格无效");
        return new OutputFacts(
            "AIFF",
            (int)Math.Round(rate),
            bits,
            channels,
            frames,
            rate > 0 ? frames / rate : null);
    }

    // ISO BMFF: a single version-0 ALAC sample entry and a 24-byte ALACSpecificConfig.
    internal static OutputFacts ReadAlac(string path)
    {
        using var f=File.OpenRead(path);
        const string error="无法验证 M4A 内的 ALAC 规格，请手动核对。";
        var stsd=FindBox(f,0,f.Length,["moov","trak","mdia","minf","stbl","stsd"])
            ??throw new InvalidDataException(error);
        if(stsd.Size<88)throw new InvalidDataException(error);
        f.Position=stsd.Start+12;
        Span<byte> data=stackalloc byte[76]; f.ReadExactly(data);
        if(BinaryPrimitives.ReadUInt32BigEndian(data)!=1 ||
           BinaryPrimitives.ReadUInt32BigEndian(data[4..])!=stsd.Size-16 ||
           !data[8..12].SequenceEqual("alac"u8) || BinaryPrimitives.ReadUInt16BigEndian(data[20..])!=0 ||
           BinaryPrimitives.ReadUInt32BigEndian(data[40..])!=36 || !data[44..48].SequenceEqual("alac"u8))
            throw new InvalidDataException(error);
        int rate=checked((int)BinaryPrimitives.ReadUInt32BigEndian(data[72..]));
        return new OutputFacts("ALAC",rate,data[57],data[61],null,null);
    }

    private static OutputFacts ReadM4a(string path)
    {
        using var stream = File.OpenRead(path);
        var stsd = FindBox(stream, 0, stream.Length, ["moov", "trak", "mdia", "minf", "stbl", "stsd"]);
        if (stsd is null) throw new InvalidDataException("M4A 缺少 stsd box");

        var (start, size) = stsd.Value;
        if (size < 16 + 36) throw new InvalidDataException("M4A stsd 长度异常");
        stream.Position = start + 8;
        Span<byte> full = stackalloc byte[8];
        stream.ReadExactly(full);
        var entryCount = BinaryPrimitives.ReadUInt32BigEndian(full[4..8]);
        if (entryCount == 0) throw new InvalidDataException("M4A stsd 没有编码项");

        stream.Position = start + 16;
        Span<byte> entry = stackalloc byte[36];
        stream.ReadExactly(entry);
        var entrySize = BinaryPrimitives.ReadUInt32BigEndian(entry[..4]);
        var type = Encoding.ASCII.GetString(entry[4..8]);
        if (type != "mp4a") throw new InvalidDataException($"M4A 首个编码项为 {type}，不是 AAC");
        if (entrySize < 36) throw new InvalidDataException("M4A mp4a 项长度异常");

        var channels = BinaryPrimitives.ReadUInt16BigEndian(entry[24..26]);
        var bits = BinaryPrimitives.ReadUInt16BigEndian(entry[26..28]);
        var mp4aRate = BinaryPrimitives.ReadUInt32BigEndian(entry[32..36]) >> 16;

        // ffmpeg writes the AAC ASC/mdhd rate correctly for 96 kHz, but can
        // leave the legacy mp4a sample-entry rate at 48 kHz. Use the larger
        // of the two so a 96 kHz AAC stream cannot pass as 48 kHz.
        var mdhd = FindBox(stream, 0, stream.Length, ["moov", "trak", "mdia", "mdhd"]);
        var timescale = mdhd is null ? 0 : ReadMdhdTimescale(stream, mdhd.Value.Start);
        var rate = Math.Max((int)mp4aRate, timescale);
        return new OutputFacts("M4A", rate, bits, channels, null, null);
    }

    private static int ReadMdhdTimescale(Stream stream, long start)
    {
        stream.Position = start + 8;
        Span<byte> head = stackalloc byte[4];
        stream.ReadExactly(head);
        stream.Position = start + (head[0] == 1 ? 28 : 20);
        Span<byte> value = stackalloc byte[4];
        stream.ReadExactly(value);
        return (int)BinaryPrimitives.ReadUInt32BigEndian(value);
    }

    private static OutputFacts ReadAac(string path)
    {
        using var stream = File.OpenRead(path);
        Span<byte> header = stackalloc byte[7];
        stream.ReadExactly(header);
        if (header[0] != 0xFF || (header[1] & 0xF0) != 0xF0)
            throw new InvalidDataException("AAC ADTS 头无效");
        var profile = (header[2] >> 6) & 0x3;
        if (profile != 1) throw new InvalidDataException("AAC 不是 AAC-LC");
        var rateIndex = (header[2] >> 2) & 0xF;
        int[] rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];
        if (rateIndex >= rates.Length) throw new InvalidDataException("AAC ADTS 采样率索引无效");
        var channels = ((header[2] & 1) << 2) | ((header[3] >> 6) & 0x3);
        if (channels == 0) throw new InvalidDataException("AAC ADTS 声道配置无效");
        return new OutputFacts("AAC", rates[rateIndex], 16, channels, null, null);
    }

    private static (long Start, long Size)? FindBox(Stream stream, long start, long end, string[] path, int index = 0)
    {
        var pos = start;
        Span<byte> header = stackalloc byte[8];
        Span<byte> large = stackalloc byte[8];
        while (pos + 8 <= end)
        {
            stream.Position = pos;
            stream.ReadExactly(header);
            var size = (long)BinaryPrimitives.ReadUInt32BigEndian(header[..4]);
            var type = Encoding.ASCII.GetString(header[4..8]);
            var headerSize = 8L;
            if (size == 1)
            {
                stream.ReadExactly(large);
                size = (long)BinaryPrimitives.ReadUInt64BigEndian(large);
                headerSize = 16;
            }
            else if (size == 0)
            {
                size = end - pos;
            }
            if (size < headerSize || pos + size > end)
                throw new InvalidDataException("MP4 box 长度异常");
            if (type == path[index])
            {
                if (index == path.Length - 1) return (pos, size);
                var child = FindBox(stream, pos + headerSize, pos + size, path, index + 1);
                if (child is not null) return child;
            }
            pos += size;
        }
        return null;
    }

    private static double Extended80(ReadOnlySpan<byte> value)
    {
        if (value.Length < 10) throw new InvalidDataException("AIFF 采样率字段无效");
        var exponent = ((value[0] & 0x7F) << 8) | value[1];
        var allZero = true;
        for (var i = 2; i < 10; i++)
        {
            if (value[i] == 0) continue;
            allZero = false;
            break;
        }
        if (exponent == 0 && allZero) return 0;
        ulong mantissa = 0;
        for (var i = 2; i < 10; i++) mantissa = (mantissa << 8) | value[i];
        var number = mantissa / Math.Pow(2, 63);
        if ((value[0] & 0x80) != 0) number = -number;
        return number * Math.Pow(2, exponent - 16383);
    }
}
