using System.Buffers.Binary;
using System.Text;

namespace MixtapeNcmConverter;

internal sealed record AudioFacts(int SampleRate, int? BitsPerSample, int Channels, bool ClassicPcmWav = true);
internal static class AudioProbe
{
    internal static AudioFacts Read(string path)
    {
        var extension = Path.GetExtension(path).ToLowerInvariant();
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return extension switch
        {
            ".flac" => ReadFlac(stream),
            ".mp3" => ReadMp3(stream),
            ".wav" => ReadWav(stream),
            ".aif" or ".aiff" => ReadAiff(stream),
            _ => throw new InvalidDataException($"尚未实现 {extension} 源规格探测"),
        };
    }

    private static AudioFacts ReadFlac(Stream stream)
    {
        Span<byte> header = stackalloc byte[42];
        stream.ReadExactly(header);
        if (!header[..4].SequenceEqual("fLaC"u8) || (header[4] & 0x7f) != 0 ||
            ((header[5] << 16) | (header[6] << 8) | header[7]) != 34)
            throw new InvalidDataException("FLAC STREAMINFO 头无效");
        ulong packed = BinaryPrimitives.ReadUInt64BigEndian(header[18..26]);
        var rate = (int)((packed >> 44) & 0xfffff);
        var channels = (int)((packed >> 41) & 7) + 1;
        var bits = (int)((packed >> 36) & 31) + 1;
        if (rate is < 8000 or > 384000) throw new InvalidDataException("FLAC 采样率异常");
        return new AudioFacts(rate, bits, channels);
    }

    private static AudioFacts ReadWav(Stream stream)
    {
        using var reader = new BinaryReader(stream, Encoding.ASCII, true);
        if (Encoding.ASCII.GetString(reader.ReadBytes(4)) != "RIFF") throw new InvalidDataException("WAV RIFF 头无效");
        stream.Position = 8;
        if (Encoding.ASCII.GetString(reader.ReadBytes(4)) != "WAVE") throw new InvalidDataException("WAV WAVE 头无效");
        while (stream.Position + 8 <= stream.Length)
        {
            var id = Encoding.ASCII.GetString(reader.ReadBytes(4));
            var size = reader.ReadUInt32();
            var start = stream.Position;
            if (size > stream.Length - start) throw new InvalidDataException("WAV chunk 长度异常");
            if (id == "fmt ")
            {
                if (size < 16 || size > 512) throw new InvalidDataException("WAV fmt 长度异常");
                var data = reader.ReadBytes((int)size);
                var tag = BinaryPrimitives.ReadUInt16LittleEndian(data);
                ReadOnlySpan<byte> pcmGuid = [
                    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
                    0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
                ];
                if (tag != 1 && (tag != 0xfffe || size < 40 || !data.AsSpan(24, 16).SequenceEqual(pcmGuid)))
                    throw new InvalidDataException("设备快选仅接受 PCM WAV；此 WAV 编码不是 PCM");
                return new AudioFacts((int)BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(4)),
                    BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(14)),
                    BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(2)), tag == 1 && size == 16);
            }
            stream.Position = start + size + (size & 1);
        }
        throw new InvalidDataException("WAV 缺少 fmt chunk");
    }

    private static AudioFacts ReadAiff(Stream stream)
    {
        Span<byte> header = stackalloc byte[12];
        stream.ReadExactly(header);
        if (!header[..4].SequenceEqual("FORM"u8) ||
            !(header[8..12].SequenceEqual("AIFF"u8) || header[8..12].SequenceEqual("AIFC"u8)))
            throw new InvalidDataException("AIFF FORM 头无效");
        var formSize = BinaryPrimitives.ReadUInt32BigEndian(header[4..8]);
        if ((long)formSize + 8 != stream.Length) throw new InvalidDataException("AIFF 声明长度超出文件");
        var isAifc = header[8..12].SequenceEqual("AIFC"u8);
        var pos = 12L;
        Span<byte> chunk = stackalloc byte[8];
        while (pos + 8 <= stream.Length)
        {
            stream.Position = pos;
            stream.ReadExactly(chunk);
            var id = Encoding.ASCII.GetString(chunk[..4]);
            var size = BinaryPrimitives.ReadUInt32BigEndian(chunk[4..8]);
            var start = pos + 8;
            if (size > stream.Length - start) throw new InvalidDataException("AIFF chunk 长度异常");
            if (id == "COMM")
            {
                if (size < 18) throw new InvalidDataException("AIFF COMM 长度异常");
                var body = new byte[(int)size];
                stream.ReadExactly(body);
                var channels = BinaryPrimitives.ReadUInt16BigEndian(body.AsSpan(0, 2));
                var bits = BinaryPrimitives.ReadUInt16BigEndian(body.AsSpan(6, 2));
                var rate = Extended80(body.AsSpan(8, 10));
                if (isAifc)
                {
                    if (size < 22) throw new InvalidDataException("AIFC COMM 长度异常");
                    var compression = Encoding.ASCII.GetString(body, 18, 4);
                    if (compression is not ("NONE" or "twos"))
                        throw new InvalidDataException($"AIFC 压缩格式 {compression} 未验证；请转换为 AIFF/WAV");
                }
                if (rate is < 8000 or > 384000 || channels is < 1 or > 8 || bits is < 1 or > 32)
                    throw new InvalidDataException("AIFF 规格异常");
                return new AudioFacts((int)Math.Round(rate), bits, channels);
            }
            pos = start + size + (size & 1);
        }
        throw new InvalidDataException("AIFF 缺少 COMM chunk");
    }

    private static double Extended80(ReadOnlySpan<byte> value)
    {
        if (value.Length < 10) throw new InvalidDataException("AIFF 采样率字段无效");
        var exponent = ((value[0] & 0x7F) << 8) | value[1];
        ulong mantissa = 0;
        for (var i = 2; i < 10; i++) mantissa = (mantissa << 8) | value[i];
        var number = mantissa / Math.Pow(2, 63);
        if ((value[0] & 0x80) != 0) number = -number;
        return number * Math.Pow(2, exponent - 16383);
    }

    private static AudioFacts ReadMp3(Stream stream)
    {
        Span<byte> prefix = stackalloc byte[10];
        if (stream.Read(prefix) == 10 && prefix[..3].SequenceEqual("ID3"u8))
        {
            if (prefix[6..10].ToArray().Any(value => value >= 128)) throw new InvalidDataException("MP3 ID3 长度异常");
            var size = (prefix[6] << 21) | (prefix[7] << 14) | (prefix[8] << 7) | prefix[9];
            stream.Position = 10 + size + ((prefix[5] & 0x10) == 0 ? 0 : 10);
        }
        else stream.Position = 0;
        var scan = new byte[Math.Min(65536, (int)Math.Min(int.MaxValue, stream.Length - stream.Position))];
        stream.ReadExactly(scan);
        for (var i = 0; i + 4 <= scan.Length; i++)
        {
            if (scan[i] != 0xff || (scan[i + 1] & 0xe0) != 0xe0) continue;
            var version = (scan[i + 1] >> 3) & 3;
            var layer = (scan[i + 1] >> 1) & 3;
            var rateIndex = (scan[i + 2] >> 2) & 3;
            var bitrateIndex = (scan[i + 2] >> 4) & 15;
            if (version == 1 || layer != 1 || rateIndex == 3 || bitrateIndex is 0 or 15) continue;
            var baseRate = new[] { 44100, 48000, 32000 }[rateIndex];
            var rate = version switch { 3 => baseRate, 2 => baseRate / 2, _ => baseRate / 4 };
            return new AudioFacts(rate, null, ((scan[i + 3] >> 6) & 3) == 3 ? 1 : 2);
        }
        throw new InvalidDataException("MP3 帧头未找到，无法确认采样率");
    }
}
