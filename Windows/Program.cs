using System.Text;
using Mozhi.Core;

namespace Mozhi.Windows;

internal static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        if (args.Length == 1 && args[0] == "--mcp")
        {
            using var input = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
            using var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
            new McpServer().Run(input, output);
            return;
        }
        ApplicationConfiguration.Initialize();
        DocumentAssociation.Register();
        Application.Run(new EditorWindow(args.FirstOrDefault()));
    }
}
