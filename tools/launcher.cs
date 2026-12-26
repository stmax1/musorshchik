// Musorshchik.exe: запускает Ruby, который лежит рядом, и ждёт его завершения.
// Своя программа вместо обёртки Ocran: та передаёт пути через переменные среды в неверной кодировке,
// и из папки с русскими буквами Мусорщик не открывался.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

[assembly: AssemblyTitle("Мусорщик")]
[assembly: AssemblyProduct("Мусорщик")]
[assembly: AssemblyCompany("St_Max")]
[assembly: AssemblyCopyright("St_Max, лицензия MIT")]
[assembly: AssemblyVersion("0.0.0.0")]

static class Launcher
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hwnd, string text, string caption, uint type);

    // Обратное к разбору командной строки Windows: удваиваем \ перед кавычкой и в конце
    static string Quote(string a)
    {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
        var sb = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in a)
        {
            if (c == '\\') { slashes++; continue; }
            sb.Append('\\', c == '"' ? slashes * 2 + 1 : slashes).Append(c);
            slashes = 0;
        }
        return sb.Append('\\', slashes * 2).Append('"').ToString();
    }

    [STAThread]
    static int Main(string[] args)
    {
        string exe = Assembly.GetExecutingAssembly().Location, dir = Path.GetDirectoryName(exe);
        // путь к скрипту — от текущей папки: полный Ruby перевёл бы в кодировку системы и потерял бы буквы, которых в ней нет
        var cmd = new StringBuilder(@"src\scanner.rb");
        foreach (string a in args) cmd.Append(' ').Append(Quote(a));
        var si = new ProcessStartInfo(Path.Combine(dir, @"bin\rubyw.exe"), cmd.ToString())
            { UseShellExecute = false, WorkingDirectory = dir, RedirectStandardError = true, StandardErrorEncoding = Encoding.UTF8 };
        // настройки чужого Ruby на этом компьютере не должны влиять
        foreach (string v in new[] { "RUBYOPT", "RUBYLIB", "BUNDLE_GEMFILE", "BUNDLER_SETUP" }) si.EnvironmentVariables.Remove(v);
        si.EnvironmentVariables["GEM_HOME"] = Path.Combine(dir, "gems");
        si.EnvironmentVariables["GEM_PATH"] = Path.Combine(dir, @"lib\ruby\gems\3.4.0");
        si.EnvironmentVariables["MUSOR_EXE"] = exe;
        try
        {
            var err = new StringBuilder();
            using (var p = new Process { StartInfo = si })
            {
                p.ErrorDataReceived += (s, e) => { lock (err) if (e.Data != null && err.Length < 20000) err.AppendLine(e.Data); };
                p.Start();
                p.BeginErrorReadLine();
                p.WaitForExit(int.MaxValue); // без ожидания конца stderr: его могут держать запущенные из программы процессы
                int code = p.ExitCode;
                System.Threading.Thread.Sleep(code == 0 ? 0 : 300);
                string text;
                lock (err) text = err.ToString();
                if (code == 0 || code == -1 || text.Length == 0) return code; // -1 — завершили через Диспетчер задач
                string log = Path.Combine(Path.GetTempPath(), "Мусорщик-ошибка.txt");
                File.WriteAllText(log, text);
                MessageBoxW(IntPtr.Zero, "Мусорщик закрылся из-за ошибки. Подробности в файле:\n" + log, "Мусорщик: ошибка", 0x10);
                return code;
            }
        }
        catch (Exception e)
        {
            MessageBoxW(IntPtr.Zero, "Не удалось запустить программу, попробуйте установить её заново.\n\n" + e.Message, "Мусорщик", 0x10);
            return 1;
        }
    }
}