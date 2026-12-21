"""Build the self-contained Windows x64 release ZIP using the .NET 10 SDK."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZIP_DEFLATED, ZipFile


def runtime_notices(project, deps_file):
    with (project / "obj" / "project.assets.json").open(encoding="utf-8-sig") as source:
        roots = [Path(folder) for folder in json.load(source)["packageFolders"]]
    with deps_file.open(encoding="utf-8-sig") as source:
        libraries = json.load(source)["libraries"]
    for name in ("Microsoft.NETCore.App.Runtime.win-x64", "Microsoft.WindowsDesktop.App.Runtime.win-x64"):
        prefix = "runtimepack." + name + "/"
        version = next(key[len(prefix):] for key in libraries if key.startswith(prefix))
        package = next(root / name.lower() / version for root in roots if (root / name.lower() / version).is_dir())
        files = [p for p in package.iterdir() if p.is_file() and p.name.upper().startswith(("LICENSE", "THIRD-PARTY"))]
        if not files:
            raise RuntimeError(f"Missing runtime notices in {package}")
        for path in files:
            yield path, "licenses/" + name + "/" + path.name


def main():
    project = Path(__file__).resolve().parent
    repo = project.parent
    version = ET.parse(project / "Directory.Build.props").findtext("PropertyGroup/Version")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=repo / "build")
    args = parser.parse_args()
    dest = args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    final = dest / f"Mozhi-{version}-Windows-x64.zip"
    with tempfile.TemporaryDirectory(dir=dest) as scratch:
        work = Path(scratch)
        published = work / "app"
        subprocess.run([
            "dotnet", "publish", str(project / "Mozhi.Windows.csproj"), "-c", "Release", "-r", "win-x64",
            "--self-contained", "true", "-p:PublishSingleFile=true", "-p:IncludeNativeLibrariesForSelfExtract=true",
            "-p:IncludeAllContentForSelfExtract=true", "-p:EnableCompressionInSingleFile=true", "-p:DebugType=None", "-p:DebugSymbols=false",
            "-p:UseSharedCompilation=false", "-m:1", "--output", str(published),
        ], check=True)
        deps = project / "bin/Release/net10.0-windows/win-x64/Mozhi.deps.json"
        package = work / final.name
        with ZipFile(package, "w", ZIP_DEFLATED, compresslevel=5) as archive:
            if not (published / "Mozhi.exe").is_file():
                raise RuntimeError("Missing Windows executable")
            if not (published / "MozhiDocument.ico").is_file():
                raise RuntimeError("Missing Windows document icon")
            for path in sorted(published.rglob("*")):
                if path.is_file() and path.suffix.lower() != ".pdb":
                    archive.write(path, path.relative_to(published).as_posix())
            archive.write(project / "README.md", "使用说明.md")
            archive.write(repo / "LICENSE", "LICENSE.txt")
            for path, name in runtime_notices(project, deps):
                archive.write(path, name)
        with ZipFile(package) as archive:
            if archive.testzip() is not None:
                raise RuntimeError("Windows ZIP failed CRC verification")
        os.replace(package, final)
    print(final)


if __name__ == "__main__":
    main()
