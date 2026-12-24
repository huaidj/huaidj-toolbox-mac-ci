namespace MixtapeNcmConverter;

// One naming/metadata rule for every source: embedded tags win; when a field is missing,
// fall back to the familiar "Artist - Title" file name. This keeps UI display, converted
// tags and output filenames consistent for plain and encrypted inputs alike.
internal static class AudioMeta
{
    internal static (string Title, string Artist) FromFile(string source, IDictionary<string, string> tags)
    {
        string stem = Path.GetFileNameWithoutExtension(source);
        tags.TryGetValue("title", out var title);
        tags.TryGetValue("artist", out var artist);
        if (string.IsNullOrWhiteSpace(artist)) tags.TryGetValue("album_artist", out artist);
        if (string.IsNullOrWhiteSpace(artist) || string.IsNullOrWhiteSpace(title))
        {
            int sep = stem.IndexOf(" - ", StringComparison.Ordinal);
            if (sep > 0)
            {
                string a = stem[..sep].Trim(), t = stem[(sep + 3)..].Trim();
                if (string.IsNullOrWhiteSpace(artist)) artist = a;
                if (string.IsNullOrWhiteSpace(title)) title = t;
            }
        }
        if (string.IsNullOrWhiteSpace(title)) title = stem;
        return (title.Trim(), (artist ?? "").Trim());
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
