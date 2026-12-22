namespace MixtapeNcmConverter;
internal static partial class ConvertEngine
{
    // Filename presence only. Never infer ownership from a filename or read unbound files.
    internal static string LegacyWarning(string path)
    {
        if(!path.EndsWith(".wav",StringComparison.OrdinalIgnoreCase))return "";
        var p=Local(path);
        bool tags=File.Exists(p+".tags.json") && Find(p,"hDT4") is null;
        bool picture=(File.Exists(Path.ChangeExtension(p,"cover.jpg"))||
                      File.Exists(Path.ChangeExtension(p,"cover.png"))||
                      File.Exists(Path.ChangeExtension(p,"cover.jpeg"))) && Find(p,"hDJ4") is null;
        if(!tags&&!picture)return "";
        return "旧附件未绑定："+(tags&&picture?"备注和照片":tags?"备注":"照片")+"未带入。原件保留。";
    }
    internal static string LegacyPreview(string path)=>LegacyWarning(path).Replace("未带入","将不带入");
}
