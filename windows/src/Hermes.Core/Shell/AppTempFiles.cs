using System.Diagnostics;
using System.Text;

namespace Hermes.Core.Shell;

/// Cleans up temporary copies created by Hermes HQ in %TEMP% (shares, tile renders, markup edits, rendered pages, and log zips).
public static class AppTempFiles
{
    public static readonly IReadOnlyList<string> DirectoryPatterns =
    [
        "HQNShare-*",
        "HQNTileImage-*",
        "HQNTiles-*",
        "HQNMarkup-*",
        "HQNPaste-*",
        "HermesHQ-logs-*",
    ];

    public static readonly IReadOnlyList<string> ExactDirectories =
    [
        "HermesHQPages",
        "command-center-share",
    ];

    public static readonly IReadOnlyList<string> FilePatterns =
    [
        "Hermes HQ Logs *.zip",
    ];

    /// Best-effort purge of app-owned temp folders and log zips under `tempRoot` (default `Path.GetTempPath()`).
    /// Returns the number of entries removed. Never follows directory reparse points/symlinks.
    public static int Purge(string? tempRoot = null)
    {
        var root = string.IsNullOrWhiteSpace(tempRoot) ? Path.GetTempPath() : tempRoot;
        if (!Directory.Exists(root)) return 0;

        var removed = 0;
        foreach (var pattern in DirectoryPatterns)
        {
            IEnumerable<string> dirs;
            try { dirs = Directory.EnumerateDirectories(root, pattern); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
            foreach (var dir in dirs)
                if (TryDeleteDirectory(dir)) removed++;
        }

        foreach (var name in ExactDirectories)
        {
            var dir = Path.Combine(root, name);
            if (Directory.Exists(dir) && TryDeleteDirectory(dir)) removed++;
        }

        foreach (var pattern in FilePatterns)
        {
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(root, pattern); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
            foreach (var file in files)
            {
                try
                {
                    File.Delete(file);
                    removed++;
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }

        return removed;
    }

    private static bool TryDeleteDirectory(string path)
    {
        try
        {
            var attrs = File.GetAttributes(path);
            if ((attrs & FileAttributes.ReparsePoint) != 0)
            {
                Directory.Delete(path, recursive: false);
                return true;
            }
            Directory.Delete(path, recursive: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }
}

/// Applies the Windows NTFS Mark-of-the-Web (`Zone.Identifier` ADS, Internet zone = 3) to files downloaded from a
/// gateway before handing them to external apps so Windows Protected View / SmartScreen remain engaged.
public static class ZoneIdentifier
{
    public const string InternetZoneContent = "[ZoneTransfer]\r\nZoneId=3\r\n";

    /// Returns `<fullPath>:Zone.Identifier`, or null when the path is empty or already contains an ADS colon.
    public static string? StreamPath(string? filePath)
    {
        if (string.IsNullOrWhiteSpace(filePath)) return null;
        string full;
        try { full = Path.GetFullPath(filePath); }
        catch (Exception e) when (e is ArgumentException or NotSupportedException or PathTooLongException) { return null; }
        // Reject embedded ADS colons after any Windows drive prefix (`C:\...`).
        var start = full.Length >= 2 && char.IsAsciiLetter(full[0]) && full[1] == ':' ? 2 : 0;
        if (full.IndexOf(':', start) >= 0) return null;
        return full + ":Zone.Identifier";
    }

    /// Writes `ZoneId=3` to `filePath`'s `Zone.Identifier` ADS on Windows (or through `writer` in tests).
    public static bool TryMarkInternet(string? filePath, Action<string, string>? writer = null)
    {
        if (writer == null && !OperatingSystem.IsWindows()) return false;
        if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath)) return false;
        if (StreamPath(filePath) is not { } ads) return false;
        try
        {
            if (writer != null) writer(ads, InternetZoneContent);
            else File.WriteAllText(ads, InternetZoneContent, new UTF8Encoding(false));
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
        {
            return false;
        }
    }
}

/// Safe `explorer.exe` invocation using its full `%SystemRoot%\explorer.exe` path and `ProcessStartInfo.ArgumentList`.
public static class ExplorerLaunch
{
    public static ProcessStartInfo SelectFile(string filePath, string? windowsDirectory = null)
    {
        var winDir = string.IsNullOrWhiteSpace(windowsDirectory)
            ? Environment.GetFolderPath(Environment.SpecialFolder.Windows)
            : windowsDirectory;
        var explorer = string.IsNullOrWhiteSpace(winDir)
            ? "explorer.exe"
            : Path.Combine(winDir, "explorer.exe");
        var psi = new ProcessStartInfo
        {
            FileName = explorer,
            UseShellExecute = false,
        };
        psi.ArgumentList.Add("/select,");
        psi.ArgumentList.Add(filePath);
        return psi;
    }
}
