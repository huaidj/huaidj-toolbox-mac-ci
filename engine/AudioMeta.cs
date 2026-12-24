namespace MixtapeNcmConverter;

// One naming/metadata rule for every source: embedded tags win; when a field is missing,
// fall back to the familiar "Artist - Title" file name. This keeps UI display, converted
// tags and output filenames consistent for plain and encrypted inputs alike.
internal static class AudioMeta
{
    internal static (string Title, string Artist) FromFile(string source, IDictionary<string, string> tags)
    {
        tags.TryGetValue("title", out var title);
        tags.TryGetValue("artist", out var artist);
        if (string.IsNullOrWhiteSpace(artist)) tags.TryGetValue("album_artist", out artist);
        bool missingArtist = string.IsNullOrWhiteSpace(artist);
        bool missingTitle = string.IsNullOrWhiteSpace(title);
        if (missingArtist || missingTitle)
        {
            ReadOnlySpan<char> stem = Path.GetFileNameWithoutExtension(source.AsSpan());
            int sep = stem.IndexOf(" - ", StringComparison.Ordinal);
            if (sep > 0)
            {
                if (missingArtist) artist = stem[..sep].Trim().ToString();
                if (missingTitle) title = stem[(sep + 3)..].Trim().ToString();
            }
            if (string.IsNullOrWhiteSpace(title)) title = stem.ToString();
        }
        return ((title ?? "").Trim(), (artist ?? "").Trim());
    }

    internal static void ApplyDefaults(string source, IDictionary<string, string> tags)
    {
        var (title, artist) = FromFile(source, tags);
        if (!tags.TryGetValue("title", out var oldTitle) || string.IsNullOrWhiteSpace(oldTitle))
            tags["title"] = title;
        if ((!tags.TryGetValue("artist", out var oldArtist) || string.IsNullOrWhiteSpace(oldArtist)) && artist.Length > 0)
            tags["artist"] = artist;
    }
}
