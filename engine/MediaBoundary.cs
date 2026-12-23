using System.Collections.Concurrent;
using System.Linq;

namespace MixtapeNcmConverter;
// Path/content boundary for known rekordbox / PIONEER / AlphaTheta libraries and their
// database files. The engine repeats the same check on every file/destination it opens.
//
// fix4 (boundary v2), still no library content is ever opened:
//  * name components: directories are strict; an existing ordinary audio *file* may contain
//    "rekordbox" in its own name (e.g. "my rekordbox mix.wav") - a false positive in fix3.
//  * aliases: symlinks/junctions are resolved (not blanket-rejected) and both spellings are
//    checked, so /tmp -> /private/tmp on macOS works while an alias into a protected path is
//    still refused.  An unresolvable link fails closed.
//  * renamed library roots: only directory-entry NAMES of the file's ancestors are listed
//    (never the databases themselves); a strong marker (master.db / master.db-wal / -shm /
//    rekordbox.xml / export.pdb) makes the whole subtree a known library.
internal static class MediaBoundary {
 static readonly string[] LibraryMarkers=["master.db","master.db-wal","master.db-shm","rekordbox.xml","export.pdb"];
 static readonly ConcurrentDictionary<string,(long Stamp,bool Found)> MarkerCache=new(StringComparer.OrdinalIgnoreCase);
 internal static void ClearCaches()=>MarkerCache.Clear();

 internal static bool Allows(string path)=>Allows(path,out _);

 internal static bool Allows(string path,out string resolved){
    resolved="";
    if(string.IsNullOrWhiteSpace(path))return false;
    string full;
    try{full=Path.GetFullPath(path);}catch{return false;}
    // UNC, \\?\ extended, \\.\ device and \\?\Volume paths are never ordinary local audio.
    if(full.StartsWith(@"\\",StringComparison.Ordinal))return false;
    // Resolve links first; both the spelled path and the real target must pass. No blanket
    // "reparse point = reject": that wrongly refused /tmp and symlinked music folders.
    string canon=Resolve(full);
    if(canon.Length==0)return false;
    if(!Clean(full)||!Clean(canon))return false;
    if(HasLibraryMarker(full)||HasLibraryMarker(canon))return false;
    resolved=canon;
    return true;
 }

 static bool Clean(string full){
    bool leafAudio=IsExistingAudioFile(full);
    var parts=full.Split(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar);
    for(int i=0;i<parts.Length;i++){
       var s=parts[i].TrimEnd(' ','.').ToLowerInvariant();
       if(s.Length==0)continue;
       bool leaf=i==parts.Length-1;
       // A file such as "my rekordbox mix.wav" is ordinary audio; library words only block
       // directory components (and non-audio/unknown leaves, which keep the strict rule).
       if(!(leaf&&leafAudio)){
          if(s.Contains("rekordbox",StringComparison.Ordinal))return false;
          if(s is "pioneer" or "pioneer dj" or "pioneerdj" or "alphatheta")return false;
       }
       if(Path.GetExtension(s) is ".db" or ".edb" or ".pdb" or ".sqlite" or ".sqlite3" or ".csv")return false;
    }
    return true;
 }
 static bool IsExistingAudioFile(string full){
    try{return File.Exists(full)&&ConvertEngine.Supports(full);}catch{return false;}
 }

 // Resolve every reparse-point component (symlink/junction) to its final target. Returns ""
 // (fail closed) for a dangling or unreadable link.
 static string Resolve(string full){
    try{
       string root=Path.GetPathRoot(full)??"";
       if(root.Length==0)return "";
       string current=root;
       foreach(var seg in full.Substring(root.Length).Split(new[]{Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar},StringSplitOptions.RemoveEmptyEntries)){
          string next=Path.Combine(current,seg);
          bool isDir=Directory.Exists(next);
          bool isFile=!isDir&&File.Exists(next);
          if(isDir||isFile){
             if((File.GetAttributes(next)&FileAttributes.ReparsePoint)!=0){
                FileSystemInfo? target=isDir?new DirectoryInfo(next).ResolveLinkTarget(true):new FileInfo(next).ResolveLinkTarget(true);
                if(target==null)return "";
                current=Path.GetFullPath(target.FullName);
                continue;
             }
          }
          current=next;
       }
       return Path.GetFullPath(current);
    }catch(IOException){return "";}catch(UnauthorizedAccessException){return "";}catch(ArgumentException){return "";}
 }

 // Name-only library signature probe. A renamed rekordbox folder still normally contains
 // master.db / rekordbox.xml / export.pdb next to (or above) its audio. We enumerate entry
 // names only; the database content is never opened. Results are cached per directory with
 // the directory mtime as the invalidation stamp.
 static bool HasLibraryMarker(string full){
    string? dir=Directory.Exists(full)?full:Path.GetDirectoryName(full);
    for(string? d=dir;!string.IsNullOrEmpty(d);){
       if(DirectoryHasMarker(d))return true;
       string? parent=Path.GetDirectoryName(d);
       if(parent==d||string.IsNullOrEmpty(parent))break;
       d=parent;
    }
    return false;
 }
 static bool DirectoryHasMarker(string dir){
    try{
       if(!Directory.Exists(dir))return false;
       long stamp=Directory.GetLastWriteTimeUtc(dir).Ticks;
       if(MarkerCache.TryGetValue(dir,out var hit)&&hit.Stamp==stamp)return hit.Found;
       bool found=false;
       foreach(var entry in Directory.EnumerateFileSystemEntries(dir)){
          string n=Path.GetFileName(entry).TrimEnd(' ','.').ToLowerInvariant();
          if(Array.IndexOf(LibraryMarkers,n)>=0){found=true;break;}
       }
       MarkerCache[dir]=(stamp,found);
       return found;
    }catch(IOException){return false;}catch(UnauthorizedAccessException){return false;}catch(ArgumentException){return false;}
 }

 internal static IEnumerable<string> AudioFiles(string folder,CancellationToken ct){
    var todo=new Stack<string>();todo.Push(folder);int visited=0;
    var opt=new EnumerationOptions{IgnoreInaccessible=true,AttributesToSkip=FileAttributes.Hidden|FileAttributes.System|FileAttributes.ReparsePoint};
    while(todo.Count>0){
        string p=todo.Pop();if(!Allows(p))continue;
        foreach(var path in Directory.EnumerateFileSystemEntries(p,"*",opt)){
            ct.ThrowIfCancellationRequested();if(++visited>50000)yield break;
            if(!Allows(path))continue;
            if(Directory.Exists(path))todo.Push(path);
            else if(ConvertEngine.Supports(path))yield return path;
        }
    }
 }
}
