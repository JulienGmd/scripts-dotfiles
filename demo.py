#!/usr/bin/env python3
# Replays dotfiles.sh scenarios in a throwaway sandbox (temp HOMEs and a local remote).
# Answers are typed automatically. Press Enter between scenarios.
# Run: python3 demo.py [init|edit|push|pull|auto|other|all]   (no argument: pick from a menu)
import os, pty, shutil, subprocess, sys, tempfile, time

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dotfiles.sh")
ROOT = tempfile.mkdtemp(prefix="dotfiles-demo-")
REMOTE = f"{ROOT}/dotfiles.git"
GITCONFIG = f"{ROOT}/gitconfig"
BOLD, DIM, CYAN, RESET = "\033[1m", "\033[2m", "\033[36m", "\033[0m"


# ----- HELPERS ----------------------------------------------------------------


def home(machine):
    return f"{ROOT}/{machine}"


def env(machine, extra=None):
    e = dict(os.environ, HOME=home(machine), GIT_CONFIG_GLOBAL=GITCONFIG, GIT_PAGER="cat", EDITOR="cat")
    e.pop("VISUAL", None)
    e.update(extra or {})
    return e


def write(machine, path, text):
    path = f"{home(machine)}/{path}"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def reset():
    """Empty sandbox: an empty remote and machines A, B, C with a stock .zshrc."""
    for name in os.listdir(ROOT):
        shutil.rmtree(f"{ROOT}/{name}", ignore_errors=True)
    with open(GITCONFIG, "w") as f:
        f.write("[user]\n\tname = demo\n\temail = demo@demo\n[init]\n\tdefaultBranch = main\n")
    subprocess.run(["git", "init", "-q", "--bare", REMOTE], check=True)
    for m in "ABC":
        write(m, ".zshrc", "# stock zshrc\n")


def synced():
    """Silently set up: A pushes .zshrc and ghostty's config."""
    write("A", ".zshrc", "# zsh\n")
    write("A", ".config/ghostty/config", "theme = dark\n")
    write("A", ".config/dotfiles.conf", ".config/dotfiles.conf\n.zshrc\n.config/ghostty/\n")
    quiet("A", ["push"], ["y"])


def quiet(machine, args, answers):
    subprocess.run(["bash", SCRIPT, *args], input="".join(a + "\n" for a in answers), text=True,
                   cwd=home(machine), env=env(machine), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)


def scenario(title):
    input(f"\n{DIM}[Enter]{RESET}")
    print(f"\n{BOLD}===== {title} ====={RESET}")


def prompt(machine, cmd):
    print(f"{CYAN}{machine} ~ ❯{RESET} {cmd}", flush=True)
    time.sleep(0.4)


def shell(machine, cmd):
    """Show and run a plain shell command (file edits between dotfiles calls)."""
    prompt(machine, cmd)
    subprocess.run(cmd, shell=True, cwd=home(machine), check=True)


def dot(machine, args, answers=(), extra_env=None):
    """Run dotfiles in a pseudo-terminal, typing each answer when a question shows up ("^C" presses Ctrl+C)."""
    prompt(machine, "dotfiles " + " ".join(args))
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(home(machine))
        os.execve("/usr/bin/bash", ["bash", SCRIPT, *args], env(machine, extra_env))
    answers, tail, last = list(answers), b"", b"\n"
    while True:
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if not data:
            break
        sys.stdout.buffer.write(data)
        sys.stdout.flush()
        last = data[-1:]
        tail = (tail + data)[-50:]
        if answers and (tail.endswith(b"] ") or tail.endswith(b"): ")):
            time.sleep(0.8)
            answer = answers.pop(0)
            os.write(fd, b"\x03" if answer == "^C" else (answer + "\n").encode())
            tail = b""
    os.waitpid(pid, 0)
    if last != b"\n":  # like the shell, start the next prompt on a new line (e.g. after ^C)
        print()


# ----- DEMOS ------------------------------------------------------------------


def init():
    """Set up the repository, change its URL."""
    scenario("Push or pull before setting up")
    dot("A", ["push"])
    dot("A", ["pull"])

    scenario("Wrong repository URL")
    dot("A", ["init"], [f"{ROOT}/typo.git"])

    scenario("No URL given")
    dot("A", ["init"], [""])

    scenario("Set up")
    dot("A", ["init"], [REMOTE])

    scenario("Keep the URL with Enter")
    dot("A", ["init"], [""])

    scenario("Change the URL")
    subprocess.run(["git", "init", "-q", "--bare", f"{ROOT}/new.git"], check=True)
    dot("A", ["init"], [f"{ROOT}/new.git"])


def edit():
    """The list of paths to sync (micro opens it for real; cat here)."""
    scenario("First edit: creates a commented list")
    dot("A", ["edit"])

    scenario("Edit again: shows the list as it is")
    shell("A", "printf '.zshrc\\n.config/ghostty/\\n' >> .config/dotfiles.conf")
    dot("A", ["edit"])


def push():
    """First push, nothing to push, overwrite warning, failure, path removed."""
    quiet("A", ["init"], [REMOTE])
    write("A", ".config/ghostty/config", "theme = dark\n")

    scenario("Push before listing any path")
    dot("A", ["push"])

    scenario("Push with a typo in the list")
    shell("A", "printf '.config/dotfiles.conf\\n.zshrc\\n.config/ghosty/\\n' > .config/dotfiles.conf")
    dot("A", ["push"])

    scenario("First push: see the diff with d, then push")
    shell("A", "sed -i 's/ghosty/ghostty/' .config/dotfiles.conf")
    dot("A", ["push"], ["d", "y"])

    scenario("Push again: nothing changed")
    dot("A", ["push"])

    scenario("Push without pulling first: warning, cancel")
    quiet("B", ["init"], [REMOTE])
    quiet("B", ["pull"], ["y"])
    shell("B", "echo 'alias ll=\"ls -l\"' >> .zshrc")
    dot("B", ["push"], ["y"])
    shell("A", "echo 'theme = light' > .config/ghostty/config")
    dot("A", ["push"], ["n"])
    dot("A", ["pull"], ["y"])

    scenario("Push fails after the commit (remote not writable), then retry")
    shell("A", "echo '# more' >> .zshrc")
    subprocess.run(["chmod", "-R", "a-w", f"{REMOTE}/objects"], check=True)
    dot("A", ["push"], ["y"])
    subprocess.run(["chmod", "-R", "u+w", f"{REMOTE}/objects"], check=True)
    dot("A", ["push"], ["y"])

    scenario("A path removed from the list: it stops being synced, stays on disk")
    shell("A", "sed -i '/ghostty/d' .config/dotfiles.conf")
    dot("A", ["push"], ["y"])
    shell("A", "ls .config/ghostty")


def pull():
    """Empty remote, new machine, changes made on both machines."""
    quiet("A", ["init"], [REMOTE])

    scenario("Pull from an empty remote")
    dot("A", ["pull"])

    synced()

    scenario("New machine B: set up, pull, see the diff, accept")
    dot("B", ["init"], [REMOTE])
    dot("B", ["pull"], ["d", ""])

    scenario("Pull again: nothing changed")
    dot("B", ["pull"])

    scenario("Each machine changes a different file: pull keeps the local change, push sends it")
    shell("B", "echo 'alias ll=\"ls -l\"' >> .zshrc")
    dot("B", ["push"], ["y"])
    shell("A", "echo 'theme = light' > .config/ghostty/config")
    dot("A", ["pull"], ["y"])
    dot("A", ["push"], ["y"])

    scenario("Both machines change the same file: the remote's version wins if you accept")
    dot("B", ["pull"], ["y"])
    shell("B", "echo '# from B' >> .zshrc")
    dot("B", ["push"], ["y"])
    shell("A", "echo '# from A' >> .zshrc")
    dot("A", ["pull"], ["d", "n"])
    dot("A", ["pull"], ["y"])


def auto():
    """At login: pull and notify, or only notify when a change overlaps."""
    quiet("A", ["init"], [REMOTE])
    synced()
    write("A", ".config/dotfiles.conf", ".config/dotfiles.conf\n.zshrc\n.config/ghostty/\nlogin = pull\n")
    quiet("A", ["push"], ["y"])
    quiet("B", ["init"], [REMOTE])
    quiet("B", ["pull"], ["y"])

    scenario("The remote changed a file B didn't touch: pulled, with a notification")
    shell("A", "echo 'theme = light' > .config/ghostty/config")
    quiet("A", ["push"], ["y"])
    dot("B", ["auto"])
    shell("B", "cat .config/ghostty/config")

    scenario("Nothing new: nothing happens")
    dot("B", ["auto"])

    scenario("The remote changed a file B changed too: only a notification")
    shell("A", "echo '# from A' >> .zshrc")
    quiet("A", ["push"], ["y"])
    shell("B", "echo '# from B' >> .zshrc")
    dot("B", ["auto"])
    dot("B", ["pull"], ["n"])


def other():
    """Help, unknown command, git missing."""
    scenario("Help")
    dot("A", ["help"])

    scenario("Unknown command (usage on stderr, exit 1)")
    dot("A", ["sync"])

    scenario("git not installed")
    dot("A", ["push"], extra_env={"PATH": "/nonexistent"})


# ----- MAIN -------------------------------------------------------------------

DEMOS = {f.__name__: f for f in (init, edit, push, pull, auto, other)}


def main():
    choice = sys.argv[1] if len(sys.argv) > 1 else None
    if choice is None:
        for i, (name, f) in enumerate(DEMOS.items(), 1):
            print(f"  {i}. {name:6} {DIM}{f.__doc__}{RESET}")
        answer = input(f"Demo [1-{len(DEMOS)}, Enter = all]: ").strip()
        choice = list(DEMOS)[int(answer) - 1] if answer else "all"
    if choice != "all" and choice not in DEMOS:
        sys.exit(f"Unknown demo: {choice}. Choose from: {', '.join(DEMOS)}, all")

    for name in DEMOS if choice == "all" else [choice]:
        reset()
        print(f"\n{BOLD}##### {name}: {DEMOS[name].__doc__}{RESET}")
        DEMOS[name]()
    print(f"\n{BOLD}Done.{RESET}")


try:
    main()
except (KeyboardInterrupt, EOFError):
    print()
finally:
    subprocess.run(["chmod", "-R", "u+w", ROOT])
    shutil.rmtree(ROOT)
