import os
from pathlib import Path
import shutil
import subprocess
import tempfile


BREW_PREFIXES = (Path("/opt/homebrew"), Path("/usr/local"))
CLIENT_PATH = Path("opt/subversion/lib/libsvn_client-1.0.dylib")


def command(*arguments):
    return subprocess.check_output(arguments, text=True).splitlines()


def dependencies(library):
    # Skip the filename header and the dylib's own install name.
    for line in command("otool", "-L", str(library))[2:]:
        yield line.strip().split(" (compatibility version", 1)[0]


def collect_libraries(client):
    libraries = {}
    pending = [client.resolve()]
    while pending:
        library = pending.pop()
        if library in libraries:
            continue
        replacements = {}
        for install_name in dependencies(library):
            if install_name.startswith(("/System/Library/", "/usr/lib/")):
                continue
            dependency = Path(install_name).resolve(strict=True)
            if not any(dependency.is_relative_to(prefix) for prefix in BREW_PREFIXES):
                raise ValueError(f"Unexpected dependency in {library.name}: {install_name}")
            replacements[install_name] = dependency.name
            pending.append(dependency)
        libraries[library] = replacements
    if len({library.name for library in libraries}) != len(libraries):
        raise ValueError("The Subversion dependency graph contains duplicate library names.")
    return libraries


def copy_licenses(libraries, licenses):
    kegs = {library.parent.parent for library in libraries}
    for keg in kegs:
        formula = keg.parent.name
        for path in keg.iterdir():
            if path.is_file() and path.name.upper().startswith(("LICENSE", "NOTICE", "COPYING")):
                destination = licenses / formula / path.name
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, destination)


def main():
    if os.environ["PLATFORM_NAME"] != "macosx":
        return

    build = Path(os.environ["TARGET_BUILD_DIR"])
    runtime = build / os.environ["FRAMEWORKS_FOLDER_PATH"] / "Subversion"
    notices = build / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"] / "SubversionLicenses"
    client = next((prefix / CLIENT_PATH for prefix in BREW_PREFIXES if (prefix / CLIENT_PATH).is_file()), None)

    if client is None:
        print("warning: Install Homebrew Subversion and rebuild MSvn to enable SVN checkout.")
        for directory in (runtime, notices):
            if directory.exists():
                shutil.rmtree(directory)
        return

    libraries = collect_libraries(client)
    identity = os.environ.get("EXPANDED_CODE_SIGN_IDENTITY") or "-"
    with tempfile.TemporaryDirectory(dir=os.environ["TARGET_TEMP_DIR"]) as directory:
        staged_runtime = Path(directory) / "Subversion"
        staged_notices = Path(directory) / "SubversionLicenses"
        staged_runtime.mkdir()
        staged_notices.mkdir()

        for library, replacements in libraries.items():
            target = staged_runtime / library.name
            shutil.copyfile(library, target)
            arguments = ["install_name_tool", "-id", f"@loader_path/{library.name}"]
            for install_name, name in replacements.items():
                arguments.extend(("-change", install_name, f"@loader_path/{name}"))
            subprocess.run([*arguments, str(target)], check=True)
            subprocess.run(["codesign", "--force", "--sign", identity, str(target)], check=True)

        copy_licenses(libraries, staged_notices)
        for staged, destination in ((staged_runtime, runtime), (staged_notices, notices)):
            destination.parent.mkdir(parents=True, exist_ok=True)
            if destination.exists():
                shutil.rmtree(destination)
            staged.rename(destination)


if __name__ == "__main__":
    main()
