namespace MixtapeNcmConverter;

/// <summary>
/// Target-spec rules shared by the encoder, the report and the post-encode check.
/// Keep these limits aligned with the CDJ/XDJ manuals: MP3/AAC are 44.1/48 kHz
/// class formats, while WAV/AIFF/FLAC can carry up to 96 kHz on the modern decks.
/// </summary>
internal static class DeliveryCompatibility
{
    private static readonly int[] Rate44To96 = [44100, 48000, 88200, 96000];
    private static readonly int[] RateMp3 = [16000, 22050, 24000, 32000, 44100, 48000];
    private static readonly int[] RateAac = [16000, 22050, 24000, 32000, 44100, 48000];

    internal static bool CanPreserveOriginal(string format) =>
        format is "MP3" or "WAV" or "AIF" or "AIFF" or "FLAC" or "M4A" or "AAC";

    internal static int? MaxRate(OutputPreset preset) => preset switch
    {
        OutputPreset.Mp3 => 48000,
        OutputPreset.M4a => 48000,
        _ => null,
    };

    internal static string Label(OutputPreset preset) => preset switch
    {
        OutputPreset.Original => "原始编码",
        OutputPreset.CdjCompatible => "旧机兼容",
        OutputPreset.Wav16 => "WAV 16-bit",
        OutputPreset.Wav24 => "WAV 24-bit",
        OutputPreset.Mp3 => "MP3",
        OutputPreset.Flac => "FLAC",
        OutputPreset.Aiff16 => "AIFF 16-bit",
        OutputPreset.Aiff24 => "AIFF 24-bit",
        OutputPreset.M4a => "M4A/AAC",
        _ => preset.ToString(),
    };

    /// <summary>
    /// Maps a source rate onto the highest sensible rate for a lossy preset.
    /// 88.2/176.4 kHz sources go to 44.1 kHz, everything above 48 kHz goes to 48 kHz.
    /// </summary>
    internal static int ClampRate(OutputPreset preset, int sourceRate)
    {
        if (MaxRate(preset) is not int max || sourceRate <= max) return sourceRate;
        return sourceRate is 88200 or 176400 ? 44100 : 48000;
    }

    internal static void EnsureExplicitRate(OutputPreset preset, int? rate)
    {
        if (rate is int selected && MaxRate(preset) is int max && selected > max)
            throw new InvalidDataException($"{Label(preset)} 最高 {max / 1000.0:0.#} kHz；请把采样率改为 44.1 或 48 kHz");
    }

    /// <summary>
    /// Post-encode gate. Throws when the produced file is outside the target
    /// device envelope; callers turn that into a failed conversion, not "成功".
    /// </summary>
    internal static void EnsureOutput(OutputPreset preset, OutputFacts facts)
    {
        if (facts.Channels is < 1 or > 2)
            throw new InvalidDataException($"输出为 {facts.Channels} 声道；CDJ/XDJ 只支持单声道或立体声");
        if (facts.Duration is <= 0)
            throw new InvalidDataException("输出时长无效");

        var expected = ContainerFor(preset);
        if (expected is not null && !string.Equals(expected, facts.Container, StringComparison.Ordinal))
            throw new InvalidDataException($"输出容器为 {facts.Container}，与预设 {Label(preset)} 的 {expected} 不一致");

        switch (preset)
        {
            case OutputPreset.Wav16:
            case OutputPreset.Aiff16:
                RequireRate(facts.SampleRate, Rate44To96, Label(preset));
                RequireBits(facts.BitsPerSample, 16, Label(preset));
                break;
            case OutputPreset.Wav24:
            case OutputPreset.Aiff24:
                RequireRate(facts.SampleRate, Rate44To96, Label(preset));
                RequireBits(facts.BitsPerSample, 24, Label(preset));
                break;
            case OutputPreset.Flac:
                RequireRate(facts.SampleRate, Rate44To96, "FLAC");
                RequireBits(facts.BitsPerSample, 16, 24, "FLAC");
                break;
            case OutputPreset.Mp3:
                RequireRate(facts.SampleRate, RateMp3, "MP3");
                break;
            case OutputPreset.M4a:
                RequireRate(facts.SampleRate, RateAac, "M4A/AAC");
                RequireBits(facts.BitsPerSample, 16, "M4A/AAC");
                break;
            case OutputPreset.Original:
                EnsureOriginal(facts);
                break;
        }
    }

    private static void EnsureOriginal(OutputFacts facts)
    {
        switch (facts.Container)
        {
            case "WAV":
            case "AIFF":
            case "FLAC":
                RequireRate(facts.SampleRate, Rate44To96, facts.Container);
                RequireBits(facts.BitsPerSample, 16, 24, facts.Container);
                break;
            case "MP3":
                RequireRate(facts.SampleRate, RateMp3, "MP3");
                break;
            case "M4A":
                RequireRate(facts.SampleRate, RateAac, "M4A/AAC");
                RequireBits(facts.BitsPerSample, 16, "M4A/AAC");
                break;
            case "AAC":
                RequireRate(facts.SampleRate, RateAac, "AAC");
                break;
            default:
                throw new InvalidDataException($"原始编码容器 {facts.Container} 未验证；请改选 WAV/FLAC 等 CDJ 可播格式");
        }
    }

    private static string? ContainerFor(OutputPreset preset) => preset switch
    {
        OutputPreset.Wav16 or OutputPreset.Wav24 => "WAV",
        OutputPreset.Aiff16 or OutputPreset.Aiff24 => "AIFF",
        OutputPreset.Mp3 => "MP3",
        OutputPreset.Flac => "FLAC",
        OutputPreset.M4a => "M4A",
        _ => null,
    };

    private static void RequireRate(int rate, int[] allowed, string label)
    {
        if (!allowed.Contains(rate))
            throw new InvalidDataException(
                $"输出采样率 {rate} Hz 不在 {label} 的 CDJ/XDJ 允许范围（{string.Join("/", allowed)} Hz）");
    }

    private static void RequireBits(int? bits, int expected, string label)
    {
        if (bits != expected)
            throw new InvalidDataException(
                $"输出位深 {bits?.ToString() ?? "未知"} 与 {label} 的 {expected}-bit 目标不一致");
    }

    private static void RequireBits(int? bits, int first, int second, string label)
    {
        if (bits != first && bits != second)
            throw new InvalidDataException(
                $"输出位深 {bits?.ToString() ?? "未知"} 不在 {label} 的 {first}/{second}-bit 范围");
    }
}
