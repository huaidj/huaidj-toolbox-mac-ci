using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace MixtapeNcmConverter;

// Pure C# NCM reader for the macOS engine: fast header-only inspection for queue import,
// and one-shot decryption to a private temp folder immediately before conversion.
internal static class NcmAudio
{
    private static readonly byte[] CoreKey = Encoding.ASCII.GetBytes("hzHRAmso5kInbaxW");
    private static readonly byte[] MetaKey = Encoding.ASCII.GetBytes(@"#14ljk_!\]&0U<'(");
    private static readonly object Gate = new();

    internal sealed record Header(string Title, string Artist, string Album, string Payload, byte[]? Cover);

    internal static bool IsNcm(string path) => Path.GetExtension(path).Equals(".ncm", StringComparison.OrdinalIgnoreCase);

    private static string TempRoot => Path.Combine(Path.GetTempPath(), "HuaiDJ", "ncm-decode");

    internal static Header ReadHeader(string path, bool includeCover)
    {
        if (!MediaBoundary.Allows(path)) throw new InvalidDataException("请选择独立普通音频。");
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return ParseInternal(f, includeCover).Meta;
    }

    private sealed record ParsedWithBox(Header Meta, byte[] Box, long AudioOffset);

    private static ParsedWithBox ParseFull(string path, bool includeCover)
    {
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return ParseInternal(f, includeCover);
    }

    private static ParsedWithBox ParseInternal(FileStream f, bool includeCover)
    {
        try
        {
            using var br = new BinaryReader(f, Encoding.UTF8, true);
            if (!br.ReadBytes(8).AsSpan().SequenceEqual("CTENFDAM"u8)) throw new InvalidDataException("不是有效的 NCM 文件。");
            br.ReadBytes(2);
            int keyLen = checked((int)br.ReadUInt32());
            if (keyLen <= 0 || keyLen > 1_048_576 || keyLen > f.Length - f.Position) throw new InvalidDataException("NCM 密钥区无效。");
            var keyEnc = br.ReadBytes(keyLen);
            for (int i = 0; i < keyEnc.Length; i++) keyEnc[i] ^= 0x64;
            var keyPlain = AesDecrypt(keyEnc, CoreKey);
            if (!keyPlain.AsSpan().StartsWith("neteasecloudmusic"u8)) throw new InvalidDataException("NCM 密钥区校验失败。");
            var box = Keybox(keyPlain[17..]);
            int metaLen = checked((int)br.ReadUInt32());
            string title = "", artist = "", album = "";
            if (metaLen > 0)
            {
                if (metaLen > 4 * 1024 * 1024 || metaLen > f.Length - f.Position) throw new InvalidDataException("NCM 元数据区无效。");
                var metaEnc = br.ReadBytes(metaLen);
                for (int i = 0; i < metaEnc.Length; i++) metaEnc[i] ^= 0x63;
                const string prefix = "163 key(Don't modify):";
                if (metaEnc.Length > prefix.Length && Encoding.ASCII.GetString(metaEnc, 0, prefix.Length) == prefix)
                {
                    var chars = Encoding.ASCII.GetChars(metaEnc, prefix.Length, metaEnc.Length - prefix.Length).Where(c => c is not ('\r' or '\n')).ToArray();
                    var metaPlain = AesDecrypt(Convert.FromBase64String(new string(chars)), MetaKey);
                    if (metaPlain.AsSpan().StartsWith("music:"u8))
                    {
                        using var doc = JsonDocument.Parse(metaPlain[6..]);
                        if (doc.RootElement.ValueKind == JsonValueKind.Object)
                        {
                            title = doc.RootElement.TryGetProperty("musicName", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() ?? "" : "";
                            album = doc.RootElement.TryGetProperty("album", out var al) && al.ValueKind == JsonValueKind.String ? al.GetString() ?? "" : "";
                            if (doc.RootElement.TryGetProperty("artist", out var ar) && ar.ValueKind == JsonValueKind.Array)
                                artist = string.Join(" / ", ar.EnumerateArray().Select(a => a.ValueKind == JsonValueKind.Array && a.GetArrayLength() > 0 && a[0].ValueKind == JsonValueKind.String ? a[0].GetString() : null).Where(s => !string.IsNullOrWhiteSpace(s)));
                        }
                    }
                }
            }
            br.ReadBytes(5);
            int reservedCover = checked((int)br.ReadUInt32());
            int actualCover = checked((int)br.ReadUInt32());
            if (reservedCover < 0 || actualCover < 0 || actualCover > reservedCover || reservedCover > f.Length - f.Position) throw new InvalidDataException("NCM 封面区无效。");
            byte[]? cover = null;
            if (includeCover)
            {
                if (actualCover > 0) cover = br.ReadBytes(actualCover);
                if (reservedCover > actualCover) br.ReadBytes(reservedCover - actualCover);
            }
            else f.Seek(reservedCover, SeekOrigin.Current);
            long audioOffset = f.Position;
            string payload = "";
            var probe = br.ReadBytes(16);
            Crypt(probe, box, 0);
            if (probe.AsSpan().StartsWith("fLaC"u8)) payload = "FLAC";
            else if (probe.Length >= 3 && (probe.AsSpan(0, 3).SequenceEqual("ID3"u8) || (probe[0] == 0xFF && (probe[1] & 0xE0) == 0xE0))) payload = "MP3";
            return new ParsedWithBox(new Header(title.Trim(), artist.Trim(), album.Trim(), payload, cover), box, audioOffset);
        }
        catch (InvalidDataException) { throw; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException or FormatException or JsonException or OverflowException or ArgumentException)
        {
            throw new InvalidDataException("NCM 文件头无法读取，文件可能已损坏。", ex);
        }
    }

    internal static string Decode(string source, CancellationToken ct)
    {
        if (!IsNcm(source)) return source;
        if (!MediaBoundary.Allows(source)) throw new InvalidDataException("请选择独立普通音频。");
        ct.ThrowIfCancellationRequested();
        var parsed = ParseFull(source, true);
        string ext = parsed.Meta.Payload switch { "FLAC" => ".flac", "MP3" => ".mp3", _ => throw new InvalidDataException("不支持的 NCM 内嵌音频格式。") };
        string dir = Path.Combine(TempRoot, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            CleanupOld();
            string raw = Path.Combine(dir, "raw" + ext);
            using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (var output = new FileStream(raw, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                input.Position = parsed.AudioOffset;
                var buffer = new byte[65536];
                long offset = 0;
                while (true)
                {
                    ct.ThrowIfCancellationRequested();
                    int n = input.Read(buffer, 0, buffer.Length);
                    if (n <= 0) break;
                    Crypt(buffer.AsSpan(0, n), parsed.Box, offset);
                    output.Write(buffer, 0, n);
                    offset += n;
                }
                output.Flush(true);
            }
            string stem = Path.GetFileNameWithoutExtension(source);
            if (string.IsNullOrWhiteSpace(stem)) stem = "audio";
            string target = Path.Combine(dir, stem + ext);
            bool hasMeta = parsed.Meta.Title.Length > 0 || parsed.Meta.Artist.Length > 0 || parsed.Meta.Album.Length > 0;
            bool hasCover = parsed.Meta.Cover is { Length: > 0 };
            if (!hasMeta && !hasCover)
            {
                File.Move(raw, target, true);
                return target;
            }
            string? coverFile = null;
            if (hasCover)
            {
                coverFile = Path.Combine(dir, parsed.Meta.Cover!.AsSpan().StartsWith(new byte[] { 0x89, 0x50, 0x4E, 0x47 }) ? "cover.png" : "cover.jpg");
                File.WriteAllBytes(coverFile, parsed.Meta.Cover!);
            }
            var args = new List<string> { "-i", raw };
            if (coverFile != null) args.AddRange(["-i", coverFile]);
            args.AddRange(["-map", "0:a:0"]);
            if (coverFile != null) args.AddRange(["-map", "1:v:0", "-c:a", "copy", "-c:v", "copy"]);
            else args.AddRange(["-c:a", "copy"]);
            if (ext == ".mp3") args.AddRange(["-id3v2_version", "3"]);
            if (parsed.Meta.Title.Length is > 0 and <= 65535) args.AddRange(["-metadata", "title=" + parsed.Meta.Title]);
            if (parsed.Meta.Artist.Length is > 0 and <= 65535) args.AddRange(["-metadata", "artist=" + parsed.Meta.Artist]);
            if (parsed.Meta.Album.Length is > 0 and <= 65535) args.AddRange(["-metadata", "album=" + parsed.Meta.Album]);
            if (coverFile != null) args.AddRange(["-metadata:s:v:0", "comment=Cover (front)"]);
            args.Add(target);
            Media.Run(false, args, "NCM 元数据/封面写入失败。", ct).GetAwaiter().GetResult();
            if (!File.Exists(target) || new FileInfo(target).Length == 0) throw new InvalidDataException("NCM 解密输出为空。");
            return target;
        }
        catch
        {
            try { Directory.Delete(dir, true); } catch { }
            throw;
        }
    }

    internal static void Cleanup(string decodedPath)
    {
        string? dir = Path.GetDirectoryName(decodedPath);
        if (dir == null) return;
        string full = Path.GetFullPath(dir);
        string root = Path.GetFullPath(TempRoot) + Path.DirectorySeparatorChar;
        if (full.StartsWith(root, StringComparison.Ordinal)) { try { Directory.Delete(full, true); } catch { } }
    }

    private static void CleanupOld()
    {
        try
        {
            if (!Directory.Exists(TempRoot)) return;
            foreach (var d in Directory.EnumerateDirectories(TempRoot))
                try { if (Directory.GetCreationTimeUtc(d) < DateTime.UtcNow.AddDays(-1)) Directory.Delete(d, true); } catch { }
        }
        catch { }
    }

    private static byte[] AesDecrypt(byte[] data, byte[] key)
    {
        if (data.Length == 0 || data.Length % 16 != 0) throw new InvalidDataException("NCM 加密块长度无效。");
        using var aes = Aes.Create(); aes.Key = key; aes.Mode = CipherMode.ECB; aes.Padding = PaddingMode.PKCS7;
        using var dec = aes.CreateDecryptor();
        return dec.TransformFinalBlock(data, 0, data.Length);
    }

    private static byte[] Keybox(byte[] key)
    {
        if (key.Length == 0 || key.Length > 256) throw new InvalidDataException("NCM 流密钥长度无效。");
        var box = new byte[256];
        for (int i = 0; i < 256; i++) box[i] = (byte)i;
        byte last = 0;
        for (int i = 0; i < 256; i++)
        {
            byte swap = box[i];
            byte c = (byte)(swap + last + key[i % key.Length]);
            box[i] = box[c]; box[c] = swap; last = c;
        }
        return box;
    }

    private static void Crypt(Span<byte> data, byte[] box, long offset)
    {
        for (int i = 0; i < data.Length; i++)
        {
            int j = (int)((offset + i + 1) & 255);
            int a = box[j];
            int idx = (box[j] + (int)box[(a + j) & 255]) & 255;
            data[i] ^= box[idx];
        }
    }
}
