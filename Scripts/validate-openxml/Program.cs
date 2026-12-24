// Validates Office files with Microsoft's Open XML SDK: schema and semantic rules of Office 2019 and Microsoft 365.
// validate-openxml <file or folder>... prints one JSON object per file and fails if any file has an error.
using System.Collections.Concurrent;
using System.Text.Encodings.Web;
using System.Text.Json;
using DocumentFormat.OpenXml;
using DocumentFormat.OpenXml.Packaging;
using DocumentFormat.OpenXml.Validation;

FileFormatVersions[] versions = [FileFormatVersions.Office2019, FileFormatVersions.Microsoft365];
string[] word = [".docx", ".docm", ".dotx", ".dotm"];
string[] excel = [".xlsx", ".xlsm", ".xltx", ".xltm"];
string[] powerPoint = [".pptx", ".pptm", ".potx", ".potm", ".ppsx", ".ppsm"];
string[] all = [.. word, .. excel, .. powerPoint];
var json = new JsonSerializerOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

string Extension(string path) => Path.GetExtension(path).ToLowerInvariant();

OpenXmlPackage Open(string path)
{
    var extension = Extension(path);
    if (word.Contains(extension)) return WordprocessingDocument.Open(path, false);
    if (excel.Contains(extension)) return SpreadsheetDocument.Open(path, false);
    return PresentationDocument.Open(path, false);
}

List<Finding> Check(string path)
{
    var found = new Dictionary<(string, string, string), List<string>>();
    void Add(string id, string place, string text, string version)
    {
        if (!found.TryGetValue((id, place, text), out var list)) found[(id, place, text)] = list = [];
        if (!list.Contains(version)) list.Add(version);
    }
    foreach (var version in versions)
    {
        try
        {
            using var package = Open(path);
            foreach (var error in new OpenXmlValidator(version) { MaxNumberOfErrors = 0 }.Validate(package))
                Add(error.Id, $"{error.Part?.Uri}{error.Path?.XPath}", error.Description, version.ToString());
        }
        catch (Exception error)
        {
            // A package that the SDK cannot open or walk is a finding about that file, not a reason to stop.
            Add("Exception", error.GetType().Name, error.Message, version.ToString());
        }
    }
    return [.. found.Select(entry => new Finding(entry.Key.Item1, entry.Key.Item2, entry.Key.Item3, entry.Value))];
}

var files = args.SelectMany(path => Directory.Exists(path)
    ? Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories).Where(file => all.Contains(Extension(file)))
    : [path]).Order(StringComparer.Ordinal).ToList();
if (files.Count == 0)
{
    Console.Error.WriteLine("usage: validate-openxml <file or folder>...   (no Office file found)");
    return 2;
}
var invalid = 0;
var queue = new ConcurrentQueue<string>(files);
void Work()
{
    while (queue.TryDequeue(out var file))
    {
        var errors = Check(file);
        if (errors.Count > 0) Interlocked.Increment(ref invalid);
        var line = JsonSerializer.Serialize(new { file, errors }, json);
        lock (json) Console.WriteLine(line);
    }
}
// The SDK walks elements recursively, so deeply nested files need more stack than a pool thread has.
var threads = Enumerable.Range(0, Math.Min(4, Environment.ProcessorCount)).Select(_ => new Thread(Work, 256 << 20)).ToList();
threads.ForEach(thread => thread.Start());
threads.ForEach(thread => thread.Join());
Console.Error.WriteLine($"{files.Count} files, {invalid} with errors");
return invalid == 0 ? 0 : 1;

record Finding(string id, string place, string text, List<string> versions);
