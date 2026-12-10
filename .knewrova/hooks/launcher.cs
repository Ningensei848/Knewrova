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

    private static bool IsPipelineCommand(string[] args)
    {
        for (int i = 0; i < args.Length; ++i)
        {
            string arg = args[i];
            if (arg == "-c" || arg == "-C" || arg == "--git-dir" || arg == "--work-tree" ||
                arg == "--namespace" || arg == "--config-env") { ++i; continue; }
            if (arg.StartsWith("--git-dir=") || arg.StartsWith("--work-tree=") ||
                arg.StartsWith("--config-env=") || arg == "--no-pager" || arg == "--paginate" ||
                arg == "--no-optional-locks" || arg == "--literal-pathspecs") continue;
            return arg == "commit" || arg == "push" || arg == "pull" || arg == "merge";
        }
        return false;
    }

    public static int Main(string[] args)
    {
        try
        {
            string[] paths = File.ReadAllLines(Assembly.GetExecutingAssembly().Location + ".paths", Encoding.UTF8);
            if (paths.Length != 3) throw new InvalidDataException("Expected the Git, Bash and adapter paths.");
            // .NET Framework creates its StandardInput writer with
            // Console.InputEncoding. Suppress an extra UTF-8 preamble on
            // the native pipe; the caller's bytes are forwarded separately.
            Console.InputEncoding = new UTF8Encoding(false);
            var start = new ProcessStartInfo();
            bool managed = IsPipelineCommand(args);
            start.FileName = managed ? paths[1] : paths[0];
            start.Arguments = managed ? Quote(paths[2]) : "";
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
                    finally { try { child.StandardInput.BaseStream.Close(); } catch (ObjectDisposedException) { } }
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
