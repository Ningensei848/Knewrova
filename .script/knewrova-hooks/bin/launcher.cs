using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

internal static class Launcher
{
    // Encode arguments according to the Windows command-line parsing rules.
    private static string Quote(string argument)
    {
        return "\"" + Regex.Replace(argument, "(\\\\*)(\"|$)", delegate(Match match) {
            string backslashes = match.Groups[1].Value;
            return match.Groups[2].Value == "\"" ? backslashes + backslashes + "\\\"" : backslashes + backslashes;
        }) + "\"";
    }

    public static int Main(string[] args)
    {
        try
        {
            string[] paths = File.ReadAllLines(Assembly.GetExecutingAssembly().Location + ".paths", Encoding.UTF8);
            if (paths.Length != 3) throw new InvalidDataException("Expected the Git, Bash and adapter paths.");
            var start = new ProcessStartInfo();
            start.FileName = paths[1];
            start.Arguments = Quote(paths[2]);
            foreach (string argument in args) start.Arguments += " " + Quote(argument);
            start.EnvironmentVariables["KNEWROVA_REAL_GIT"] = paths[0].Replace('\\', '/');
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            start.RedirectStandardInput = true;
            using (Process child = Process.Start(start))
            {
                Task output = child.StandardOutput.BaseStream.CopyToAsync(Console.OpenStandardOutput());
                Task error = child.StandardError.BaseStream.CopyToAsync(Console.OpenStandardError());
                // Git may consume binary or NUL-delimited input. Relay bytes, closing
                // the child input when the caller's stream is exhausted.
                Task.Run(async delegate {
                    try { await Console.OpenStandardInput().CopyToAsync(child.StandardInput.BaseStream); }
                    catch (IOException) { }
                    finally { try { child.StandardInput.Close(); } catch (ObjectDisposedException) { } }
                });
                child.WaitForExit();
                Task.WaitAll(output, error);
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("[Knewrova] " + error.Message);
            return 1;
        }
    }
}
