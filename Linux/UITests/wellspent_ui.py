"""The tool the Linux UI tests drive WellSpent with.

It finds what's on screen by its role and its words, through the accessibility
tree GTK publishes (AT-SPI), and acts the way a person does: a press, typed
words, a key. It never clicks at a place on the screen.

Tests say what a person does and sees, in the scenario's words. How to reach a
thing on screen belongs here, never in a test. When something can't be found
by its role and words, the fix goes here or in the app's accessibility labels.
"""

import contextlib
import datetime
import glob
import itertools
import json
import os
import re
import secrets
import shutil
import signal
import sqlite3
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib  # noqa: E402

# How long a step waits for the screen to show what it expects. The test
# display is about three times slower than a desktop.
WAIT = float(os.environ.get("WELLSPENT_UI_WAIT", "15"))
# How long a control may say it has no action before a press gives up.
PRESS_WAIT = 5
# The main window's title: the app's name, "WellSpent" or "WellSpent Staging".
MAIN_WINDOW = "WellSpent"
OUT = os.environ.get("WELLSPENT_UI_OUT", "/tmp/wellspent-ui")


class ScreenError(AssertionError):
    """The screen didn't show what a step expected. A picture of it is kept."""


# MARK: - Elements


# The signals an app dies of when it crashes, as against being asked to quit.
_CRASH_SIGNALS = {signal.SIGSEGV, signal.SIGABRT, signal.SIGTRAP, signal.SIGBUS, signal.SIGILL, signal.SIGFPE}


def _crashed(status):
    """Whether an exit status is a crash. The app runs under dbus-run-session,
    which passes on a signal as 128 plus its number; Python gives a signal
    that ended the process itself as its negative."""
    if status is None:
        return False
    number = -status if status < 0 else status - 128 if status > 128 else None
    return number in _CRASH_SIGNALS


# What the tree says about a node a redraw replaced, as against an app that
# stopped answering.
_REPLACED = ("No such interface", "does not exist")


def _absent(error):
    """Whether a tree error means the thing isn't there: a node a redraw
    replaced, or one without that part, such as a button with no text. Any
    other error from the tree means the app didn't answer, and a step that
    reads it as "not there" would pass on an app that has hung."""
    return not isinstance(error, GLib.GError) or any(words in str(error) for words in _REPLACED)


def _text(node):
    try:
        return Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node)) or ""
    except Exception as error:
        if _absent(error):
            return ""
        raise


def _words(node):
    """An element's words: its own name, else the text of whatever labels it
    (GTK 4.14 keeps a menu item's words there), else a label's own text."""
    try:
        name = node.get_name() or ""
    except Exception as error:
        if _absent(error):
            return ""
        raise
    if name:
        return name
    try:
        for relation in node.get_relation_set() or []:
            if relation.get_relation_type() == Atspi.RelationType.LABELLED_BY:
                targets = [relation.get_target(i) for i in range(relation.get_n_targets())]
                words = " ".join(_text(t) for t in targets).strip()
                if words:
                    return words
    except Exception as error:
        if not _absent(error):
            raise
    return _text(node) if _role(node) == "label" else ""


def _role(node):
    """A node's role, or None for a node a redraw replaced. Any other error
    from the tree means the app didn't answer, and is raised."""
    try:
        return node.get_role_name()
    except Exception as error:
        if _absent(error):
            return None
        raise


def _walk(node):
    found = []
    stack = [node]
    while stack:
        current = stack.pop()
        found.append(current)
        try:
            count = current.get_child_count()
            children = [current.get_child_at_index(i) for i in reversed(range(count))]
        except Exception as error:
            if _absent(error):
                continue
            raise
        # A child can be gone already while GTK rebuilds that part.
        stack.extend(child for child in children if child is not None)
    return found


class Element:
    """One thing on screen: a button, a text, a text box, a menu item."""

    def __init__(self, app, node, found=None):
        self.app = app
        self.node = node
        # The role and words it was found by, if it was found by both. A
        # redraw can replace its node, and then reading them again gives none.
        self.found = found

    def __repr__(self):
        # Also used to describe a step before it waits, so a node a redraw
        # replaced, or an app slow to answer, must not fail the step here.
        try:
            return f"<{self.role} {self.words!r}>"
        except Exception:
            return "<an element no longer on screen>"

    @property
    def role(self):
        return self.node.get_role_name()

    @property
    def words(self):
        return _words(self.node)

    @property
    def value(self):
        """What a screen reader says after the name, such as "48 percent used"."""
        return self.node.get_description() or ""

    @property
    def text(self):
        """What a text box holds, or a label shows."""
        return _text(self.node)

    @property
    def height(self):
        """The rendered height, for checks that words fit their controls."""
        return Atspi.Component.get_extents(self.node, Atspi.CoordType.SCREEN).height

    @property
    def placeholder(self):
        """The example an empty text box shows, such as "500.00"."""
        try:
            return self.node.get_attributes().get("placeholder-text", "")
        except Exception:
            return ""

    def _has(self, state):
        return self.node.get_state_set().contains(state)

    @property
    def enabled(self):
        return self._has(Atspi.StateType.SENSITIVE)

    @property
    def checked(self):
        """Whether a check box is ticked."""
        return self._has(Atspi.StateType.CHECKED)

    @property
    def selected(self):
        """Whether it's the one picked, such as the open budget's row."""
        return self._has(Atspi.StateType.SELECTED)

    @property
    def showing(self):
        return self._has(Atspi.StateType.SHOWING)

    @property
    def focused(self):
        """Whether the keyboard is on it."""
        return self._has(Atspi.StateType.FOCUSED)

    def all(self, role=None, words=None, starts=None):
        """Everything inside this element with that role and those words, or
        whose words start with `starts`."""
        # Read fresh, as front and main are. A step that looks inside a window
        # it found earlier, such as a sheet, would otherwise walk the window's
        # children as they were then, and miss a row drawn since (ops#395).
        self.node.clear_cache()
        found = (role, words) if role is not None and words is not None else None
        return [
            Element(self.app, n, found)
            for n in _walk(self.node)[1:]
            if (role is None or _role(n) == role)
            and (words is None or _words(n) == words)
            and (starts is None or _words(n).startswith(starts))
        ]

    def _pressable(self):
        """This, or for a menu button the button inside that does the
        pressing, once the tree says it has an action. Else None."""
        for element in [self] + self.all():
            actions = element.node.get_action_iface()
            if actions and actions.get_n_actions() > 0:
                return element
        return None

    def press(self, does_nothing=False):
        """A click, or Space on it: its first action. A press the app ignores
        fails, unless `does_nothing` says that's what the step expects, as for
        a greyed button. With `does_nothing=None` either is fine, and the
        press gives back whether it did something."""
        target = self._pressable()
        if target is None and self.role != "check box":
            # While the app redraws, after a sync, the tree can say for a
            # moment that a control has no action. Ask again before giving up.
            deadline = time.monotonic() + PRESS_WAIT
            while target is None and time.monotonic() < deadline:
                time.sleep(0.2)
                target = self._pressable()
        if target is not self:
            # A menu button carries the name and holds the button that does
            # the pressing, so press that, as a screen reader's user does.
            if target is not None:
                acted = target._ask(lambda: Atspi.Action.do_action(target.node, 0), "press")
                if acted == does_nothing:
                    raise self.app.failure(f"pressing {self!r} did {'something' if does_nothing else 'nothing'}")
                self.app.settle()
                return acted
            if self.role == "check box":
                checked = self._has(Atspi.StateType.CHECKED)
                self.app.focus(self)
                self.app.key("space")
                self.app.until(lambda: self._has(Atspi.StateType.CHECKED) != checked,
                               "Space to change the checkbox")
                return
            raise ScreenError(f"{self!r} can't be pressed")
        acted = self._ask(lambda: Atspi.Action.do_action(self.node, 0), "press")
        if acted == does_nothing:
            raise self.app.failure(f"pressing {self!r} did {'something' if does_nothing else 'nothing'}")
        self.app.settle()
        return acted

    def type(self, words):
        """Replaces what a text box holds with `words`, as selecting all and
        typing does."""
        if not self._ask(lambda: Atspi.EditableText.set_text_contents(self.node, words), "type into"):
            raise ScreenError(f"{self!r} took no words")
        self.app.settle()

    def _ask(self, call, verb):
        """A call into the app through the tree. An app that stops answering
        (the hang, wellspent-ops #238) makes the tree give up after its own
        wait, with an error of its own. That is caught here, so what the app
        was doing is kept, as a failed wait keeps it."""
        try:
            return call()
        except GLib.GError as error:
            # Not `self!r`: that asks the tree again, and gets the same error.
            raise self.app.failure(f"the app stopped answering when asked to {verb} an element ({error})") from None


# MARK: - The app



class Window(Element):
    """A window held across steps, such as a sheet: found again at its place
    among the windows each time it's read. GTK can redraw a sheet after it
    first shows, and the node held from then reads nothing and takes no
    press (ops#416). It's the window of the same role and name: at its
    place if that one matches, else the front-most that does, so a window
    opening or closing around it never makes it another window. A redraw
    while it's held is counted, and the failure dump says so. Once the
    window closes, it reads as the window it was."""

    def __init__(self, app, index, node):
        self.index = index
        self.redrawn = 0
        self._node = None
        super().__init__(app, node)
        try:
            self.kind, self.name = node.get_role_name(), _words(node)
        except Exception:
            self.kind, self.name = None, "a window"
        held = getattr(app, "held_windows", None)
        if held is None:
            held = app.held_windows = []
        held.append(self)

    @property
    def node(self):
        try:
            windows = self.app.windows()
        except Exception:
            return self._node
        def same(window):
            try:
                return window.role == self.kind and window.words == self.name
            except Exception:
                return False
        if self.index < len(windows) and same(windows[self.index]):
            now = windows[self.index].node
        else:
            matching = [window for window in windows if same(window)]
            if not matching:
                return self._node
            now = matching[-1].node
        if now is not self._node:
            self.redrawn += 1
            self._node = now
        return self._node

    @node.setter
    def node(self, node):
        self._node = node

class App:
    """One copy of WellSpent, with a home of its own, so it starts with fresh
    data and never touches anyone's budgets.

    Use `launch_fresh(test)` in a test's setUp: the app closes and its files go
    when the test ends."""

    def __init__(self, path=None):
        self.path = path or os.environ["WELLSPENT_APP"]
        self.home = tempfile.mkdtemp(prefix="wellspent-ui-")
        self.process = None
        self.pid = None
        self.launched_with = {}

    # Starting and stopping

    @property
    def fault_file(self):
        """The failure switch's file, in this copy's home. Every launch names
        it (`WELLSPENT_FAULT_FILE`); with no file, nothing fails."""
        return os.path.join(self.home, "test-faults.txt")

    def set_faults(self, *names):
        """Makes these requests fail as if the server couldn't be reached,
        such as "invitation.accept", and no others. The app reads the file on
        every request, so it takes effect at once; none turns them all off.
        Each name must be one of the app's own (`FAULTS`)."""
        unknown = set(names) - FAULTS
        if unknown:
            raise ValueError(f"not a request the app can fail: {sorted(unknown)}. It knows {sorted(FAULTS)}")
        temporary = f"{self.fault_file}.{secrets.token_hex(4)}"
        with open(temporary, "w") as file:
            file.write("".join(f"{name}\n" for name in names))
        os.replace(temporary, self.fault_file)

    @property
    def clock_file(self):
        """The test clock's file, in this copy's home."""
        return os.path.join(self.home, "test-clock.txt")

    def set_clock(self, when):
        """Puts the app's clock at `when`, a local time such as
        "2026-10-31T09:00:00". Written whole, never half: the app reads it
        each time it asks the time."""
        datetime.datetime.strptime(when, "%Y-%m-%dT%H:%M:%S")
        temporary = f"{self.clock_file}.{secrets.token_hex(4)}"
        with open(temporary, "w") as file:
            file.write(when)
        os.replace(temporary, self.clock_file)

    def debug_counts(self):
        """What a build launched with `counts` last wrote: how many times its
        window's root has drawn ("draws"), and how many screens wait on a
        reload ("watchers")."""
        with open(os.path.join(self.home, "debug-counts")) as file:
            return {name: int(value) for name, value in (line.split() for line in file if line.strip())}

    def launch(self, *arguments, day=None, undo_seconds=None, autosync_seconds=None,
               extensions=None, wartable=None, properties=None, purchases=None, plan_file=None,
               counts=False, clock=None, clock_announces=None, region="en_US.UTF-8"):
        """Starts the app, given `arguments` as a desktop would, such as an
        invite link. A staging build takes test settings, as on the Mac:
        `day` pins the money wheel to that day of this month, and
        `undo_seconds` sets how long Undo stays. `autosync_seconds` sets the
        periodic sync interval. `extensions`, `wartable`, `properties` and `purchases` control feature flags.
        `plan_file` names a file whose plan answer the app shows in place of
        the server's, read again each time the app asks (`write_plan`).
        `counts` has a test build write what `debug_counts` reads.
        `clock` puts a staging test build on the test clock at that local
        time, such as "2026-10-30T12:00:00", which `set_clock` moves while it
        runs. `clock_announces=False` has the app not notice a new day by
        itself, so only coming to the front can.
        `region` is the computer's, as a desktop names it."""
        if self.process is not None:
            raise RuntimeError("already running")
        env = dict(os.environ)
        # A crash writes its backtrace, frame by frame, to the app's log,
        # which a failure keeps beside its screenshot (wellspent-ops#421).
        env["SWIFT_BACKTRACE"] = "enable=yes,interactive=no,color=no"
        env.update(HOME=self.home, XDG_DATA_HOME=os.path.join(self.home, ".local/share"),
                   XDG_CONFIG_HOME=os.path.join(self.home, ".config"), LC_ALL=region, LANG=region)
        env.pop("LC_NUMERIC", None)
        env.pop("WELLSPENT_DAY_OF_MONTH", None)
        env.pop("WELLSPENT_UNDO_SECONDS", None)
        env.pop("WELLSPENT_AUTOSYNC_SECONDS", None)
        env.pop("WELLSPENT_FEATURE_EXTENSIONS", None)
        env.pop("WELLSPENT_FEATURE_WARTABLE", None)
        env.pop("WELLSPENT_FEATURE_PROPERTIES", None)
        env.pop("WELLSPENT_FEATURE_NATIVE", None)
        env.pop("WELLSPENT_PLAN_BUYING", None)
        env.pop("WELLSPENT_PLAN_ANSWER_FILE", None)
        env.pop("WELLSPENT_DEBUG_COUNTS_FILE", None)
        env.pop("WELLSPENT_CLOCK_FILE", None)
        env.pop("WELLSPENT_CLOCK_ANNOUNCES", None)
        if clock is not None:
            self.set_clock(clock)
            env["WELLSPENT_CLOCK_FILE"] = self.clock_file
        if clock_announces is not None:
            env["WELLSPENT_CLOCK_ANNOUNCES"] = "1" if clock_announces else "0"
        env["WELLSPENT_FAULT_FILE"] = self.fault_file
        if counts:
            env["WELLSPENT_DEBUG_COUNTS_FILE"] = os.path.join(self.home, "debug-counts")
        if plan_file is not None:
            env["WELLSPENT_PLAN_ANSWER_FILE"] = plan_file
        if day is not None:
            env["WELLSPENT_DAY_OF_MONTH"] = str(day)
        if undo_seconds is not None:
            env["WELLSPENT_UNDO_SECONDS"] = str(undo_seconds)
        if autosync_seconds is not None:
            env["WELLSPENT_AUTOSYNC_SECONDS"] = str(autosync_seconds)
        if extensions is not None:
            env["WELLSPENT_FEATURE_EXTENSIONS"] = "1" if extensions else "0"
        if wartable is not None:
            env["WELLSPENT_FEATURE_WARTABLE"] = "1" if wartable else "0"
        if properties is not None:
            env["WELLSPENT_FEATURE_PROPERTIES"] = "1" if properties else "0"
        if purchases is not None:
            env["WELLSPENT_PLAN_BUYING"] = "1" if purchases else "0"
        self.launched_with = dict(day=day, undo_seconds=undo_seconds, autosync_seconds=autosync_seconds,
                                  extensions=extensions, wartable=wartable, properties=properties,
                                  purchases=purchases, plan_file=plan_file, counts=counts,
                                  clock=clock, clock_announces=clock_announces, region=region)
        self.env = env
        _record_browser(self.home)
        self.log = open(os.path.join(self.home, "app.log"), "ab")
        # Each copy runs on a session bus and keyring of its own, as each
        # person's computer has, so several people can be on the screen at
        # once: GTK keeps one copy of an app per bus. All of them show on the
        # one accessibility tree the tests read.
        env["AT_SPI_BUS_ADDRESS"] = _accessibility_bus()
        bus_file = os.path.join(self.home, "session-bus")
        self.process = subprocess.Popen(
            ["dbus-run-session", "--", "sh", "-c",
             'printf "%s" "$DBUS_SESSION_BUS_ADDRESS" > "$WELLSPENT_UI_BUS_FILE"; '
             'eval "$(printf test-keyring | gnome-keyring-daemon --unlock --components=secrets --daemonize)"; '
             'export GNOME_KEYRING_CONTROL; exec "$0" "$@"',
             self.path, *arguments],
            env=dict(env, WELLSPENT_UI_BUS_FILE=bus_file), stdout=self.log, stderr=self.log)
        if self not in _LAUNCHED:
            _LAUNCHED.append(self)
        self.pid = self.until(lambda: _child_named(self.process.pid, os.path.basename(self.path)), "the app to start")
        self.session_bus = self.until(lambda: _read(bus_file), "the app's session bus")
        self.until(lambda: self._root() is not None and self.windows(), "the window to open")
        self.settle()
        return self

    def opened_links(self):
        """The web pages the app handed to the browser, oldest first."""
        return (_read(os.path.join(self.home, "opened-links")) or "").split()

    def launch_again(self, *arguments):
        """A second launch on this copy's computer, given `arguments`, as a
        click on an invite link while the app is open: GTK hands them to the
        copy that's open, and the second launch stops. Gives its exit status."""
        env = dict(self.env, DBUS_SESSION_BUS_ADDRESS=self.session_bus)
        done = subprocess.run([self.path, *arguments], env=env, stdout=self.log, stderr=self.log, timeout=WAIT)
        self.settle()
        return done.returncode

    def quit(self):
        """Quits as the desktop does when it closes a window: the app saves as
        it goes, so nothing is lost. Fails if the app had crashed, before or
        on quitting, so a test can't pass on an app that died. Closing is
        best effort: an app slow to close is stopped, and that isn't a
        failure."""
        if self.process is None:
            return
        pid = self.pid
        status = self.process.poll()
        if status is None:
            try:
                if pid is None:
                    self.process.terminate()
                else:
                    os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                status = self.process.wait(timeout=WAIT)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        try:
            if _crashed(status):
                raise self.failure(f"the app crashed, exit status {status}")
        finally:
            self.process = None
            self.log.close()
        if pid is not None:
            self.until(lambda: not self._roots_with(pid), "the app to leave the screen")
        self.pid = None

    def restart(self):
        """Quits and opens again, with the same data and test settings. A test
        clock stays where the test last set it."""
        self.quit()
        settings = dict(self.launched_with)
        if settings.get("clock") is not None:
            with open(self.clock_file) as file:
                settings["clock"] = file.read()
        self.launch(**settings)

    def close(self):
        try:
            self.quit()
        finally:
            shutil.rmtree(self.home, ignore_errors=True)

    # Waiting

    def settle(self):
        """A moment for GTK to draw what a step changed."""
        time.sleep(0.4)

    def until(self, check, what, wait=WAIT):
        """Waits until `check()` gives something truthy, and gives it back.
        Otherwise keeps a picture of the screen and fails, saying `what`."""
        deadline = time.monotonic() + wait
        last_error = None
        while True:
            try:
                result = check()
                if result:
                    return result
            except Exception as error:  # the tree changes under a step
                last_error = error
            # An app that has quit won't come back, so fail now. Waits nest,
            # and each would otherwise wait out its whole length.
            if self.process is not None and self.process.poll() is not None:
                raise self.failure(f"the app quit while waiting for {what}, "
                                   f"exit status {self.process.returncode}")
            if time.monotonic() > deadline:
                cause = f" ({last_error})" if last_error else ""
                raise self.failure(f"waited {wait:g}s for {what}{cause}")
            time.sleep(0.2)

    def failure(self, what):
        """What a failed step leaves behind, then the error to raise: a
        picture of the screen, the app's own log (its home goes when the test
        ends), the process's state and stacks, and the words in its
        windows."""
        picture = self.picture("failed")
        if os.path.exists(os.path.join(self.home, "app.log")):
            shutil.copyfile(os.path.join(self.home, "app.log"), picture.replace(".png", "-app.log"))
        self._note_process(picture.replace(".png", "-process.txt"))
        self._note_words(picture.replace(".png", "-words.txt"))
        return ScreenError(f"{what}. Screen: {picture}")

    def _note_process(self, path):
        """Whether the app was still running when a step failed, and what each
        of its threads was waiting on, to tell a hang from a crash or a quit."""
        lines = []
        pid = getattr(self, "pid", None)
        if pid is None:
            lines.append("no app process was started")
        elif self.process is not None and self.process.poll() is not None:
            lines.append(f"the app's session ended, exit status {self.process.returncode}")
        try:
            with open(f"/proc/{pid}/status") as status:
                lines += [l.strip() for l in status if l.startswith(("State:", "Threads:"))]
            for task in sorted(os.listdir(f"/proc/{pid}/task"), key=int):
                with open(f"/proc/{pid}/task/{task}/comm") as comm, open(f"/proc/{pid}/task/{task}/wchan") as wchan:
                    lines.append(f"thread {task} {comm.read().strip()}: waiting in {wchan.read().strip() or '-'}")
        except (OSError, TypeError):
            lines.append(f"process {pid} is gone")
        with open(path, "w") as note:
            note.write("\n".join(lines) + "\n")
        # Still running: every thread's stack, which names the lock or wait a
        # hang is stuck on. Swift's own debugger reads Swift's frames. It
        # needs the container's ptrace capability (run-in-docker.sh, CI).
        if pid is not None and os.path.exists(f"/proc/{pid}"):
            try:
                stacks = subprocess.run(["lldb", "--batch", "-p", str(pid), "-o", "thread backtrace all"],
                                        capture_output=True, text=True, timeout=120)
                with open(path.replace("-process.txt", "-stacks.txt"), "w") as out:
                    out.write(stacks.stdout + stacks.stderr)
            except (OSError, subprocess.TimeoutExpired) as error:
                with open(path, "a") as note:
                    note.write(f"no stacks: {error}\n")

    def _note_words(self, path):
        """The words in each of this copy's windows, front last. With several
        people on the screen at once, the picture shows whichever window is
        on top, which may not be this one. After the process note, so a hung
        app's stacks are kept first."""
        try:
            lines = []
            for window in self.windows():
                lines.append(f"{window.role} {window.words!r}:")
                lines += [f"  {words}" for words in self.texts(window)]
        except Exception as error:  # a hung or ended app answers nothing
            lines.append(f"no words: {error}")
        for held in getattr(self, "held_windows", []):
            if held.redrawn:
                times = "redraw" if held.redrawn == 1 else "redraws"
                lines.append(f"{held.name}: found again after {held.redrawn} {times} while held")
        with open(path, "w") as note:
            note.write("\n".join(lines) + "\n")

    def picture(self, name):
        os.makedirs(OUT, exist_ok=True)
        path = os.path.join(OUT, f"{datetime.datetime.now():%H%M%S}-{name}.png")
        subprocess.run(["import", "-window", "root", path], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return path

    # Windows

    def _roots_with(self, pid):
        desktop = Atspi.get_desktop(0)
        # Each launch registers a new app; do not retain the prior registry children.
        desktop.clear_cache()
        roots = []
        for i in range(desktop.get_child_count()):
            node = desktop.get_child_at_index(i)
            try:
                if node is not None and node.get_process_id() == pid:
                    roots.append(node)
            except Exception:
                pass
        return roots

    def _root(self):
        roots = self._roots_with(self.pid) if self.process else []
        if not roots:
            return None
        roots[0].clear_cache()
        return roots[0]

    def _showing_windows(self):
        root = self._root()
        if root is None:
            return []
        found = []
        for i in range(root.get_child_count()):
            node = root.get_child_at_index(i)
            if node is not None and node.get_state_set().contains(Atspi.StateType.SHOWING):
                found.append(Element(self, node))
        return found

    def windows(self):
        """The windows showing, oldest first: the main window, then any sheet
        or question over it. For a moment while the app redraws, after a sync,
        the tree can leave the main window out and list only a sheet, or
        nothing. A sheet would then pass for the main window, and a count
        would be one short, so this waits until the main window is back."""
        def with_main():
            found = self._showing_windows()
            return found if any(w.words.startswith(MAIN_WINDOW) for w in found) else None
        return self.until(with_main, "the main window")

    @property
    def main(self):
        return self.windows()[0]

    @property
    def front(self):
        """The window in front, where a person acts: a question, else a sheet,
        else the main window."""
        return self.until(lambda: self.windows()[-1], "a window")

    def wait_for_window(self, count, what):
        """Waits until `count` windows show, such as 2 for a sheet over the
        main window, and gives back the one in front, found again at each
        step after (Window)."""
        self.until(lambda: len(self.windows()) == count, what)
        return Window(self, count - 1, self.front.node)

    # Finding

    def find(self, role, words, within=None, wait=WAIT):
        """The one element with that role and those words, in the window in
        front unless `within` says where. Waits for it to show."""
        def one():
            place = within or self.front
            hits = [e for e in place.all(role, words) if e.showing]
            if len(hits) > 1:
                raise ScreenError(f"{len(hits)} {role}s say {words!r}; say which one with within or near")
            return hits[0] if hits else None
        return self.until(one, f"a {role} saying {words!r}", wait)

    def shows(self, words, within=None, role=None):
        """Whether something says `words` right now, without waiting."""
        place = within or self.front
        return any(e.showing for e in place.all(role, words))

    def wait_shows(self, words, within=None, role=None):
        return self.until(lambda: self.shows(words, within, role), f"something saying {words!r}")

    def wait_gone(self, words, within=None, role=None):
        return self.until(lambda: not self.shows(words, within, role), f"{words!r} to go")

    def button(self, words, within=None):
        return self.find("push button", words, within)

    def near(self, role, words, to):
        """The element with that role and words nearest to `to`, for things
        every line has, like each group's ⋯ and arrow: the one in the smallest
        part of the window holding both."""
        def nearest():
            node = to.node
            while node is not None:
                hits = [e for e in Element(self, node).all(role, words) if e.showing]
                if len(hits) == 1:
                    return hits[0]
                if len(hits) > 1:
                    raise ScreenError(f"{len(hits)} {role}s say {words!r} equally near {to!r}")
                node = node.get_parent()
            return None
        return self.until(nearest, f"a {role} saying {words!r} near {to!r}")

    def check_box(self, label, within=None, wait=WAIT):
        """The check box for `label`, such as a listing on the pick screen.
        GTK names a check box after its label only once the screen reader
        catches up, so for a while the box has no name and the label beside
        it does (wellspent-ops#395). Then it's the one check box in the
        smallest part of the window that holds the label."""
        def one():
            place = within or self.front
            named = [e for e in place.all("check box", label) if e.showing]
            if len(named) == 1:
                return named[0]
            labels = [e for e in place.all("label", label) if e.showing]
            if len(named) > 1 or len(labels) != 1:
                return None
            node = labels[0].node
            while node is not None:
                boxes = [e for e in Element(self, node).all("check box") if e.showing]
                if len(boxes) == 1:
                    return boxes[0]
                if len(boxes) > 1:
                    return None
                node = node.get_parent()
            return None
        return self.until(one, f"a check box for {label!r}", wait)

    def texts(self, within=None):
        """Every text showing, in reading order."""
        place = within or self.front
        return [e.words for e in place.all("label") if e.showing and e.words]

    def reads(self, words, within=None):
        """Whether these texts show one after another, such as a wheel's middle
        ["Left", "$517", "of $1,000"], or a figure and its amount."""
        texts = self.texts(within)
        return any(texts[i:i + len(words)] == list(words) for i in range(len(texts)))

    def wait_reads(self, words, within=None):
        return self.until(lambda: self.reads(words, within), f"{list(words)} to show in that order")

    def field(self, label, within=None):
        """The text box under a label such as "Name"."""
        return self.near("text", "", to=self.find("label", label, within))

    def focus(self, element):
        """Moves the real keyboard focus with Tab. GTK 4 does not implement
        AT-SPI grab_focus for every text control; no coordinates are used.
        It finds the element again by the role and words it was found by:
        read again, a redrawn one has none, and a slow app may not answer."""
        role, words = element.found or self.until(lambda: (element.role, element.words), f"{element!r}'s name")
        self.bring_to_front()
        for _ in range(60):
            if self.find(role, words).focused:
                return
            self.key("Tab")
        raise self.failure("Tab did not reach the requested field")

    def picker(self, label, within=None):
        """A named combo box. GTK may use its selected option as its name,
        with the stable field label in its accessible description."""
        def named():
            choices = [e for e in (within or self.front).all("combo box") if e.showing
                       and (e.words == label or e.value == label)]
            return choices[0] if len(choices) == 1 else None
        return self.until(named, f"the {label} picker")

    # The sidebar

    def group(self, name):
        """A group's name in the sidebar, the button that opens its page. The
        sidebar shows names in capitals."""
        return self.find("push button", name.upper(), within=self.main)

    def group_id(self, name):
        """A group's id, as the server knows it, read from this copy's own
        data, the way the plan answer names a group."""
        def found():
            for path in glob.glob(os.path.join(self.home, ".local/share/*/accounts/*/budget.sqlite")):
                with contextlib.closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True)) as db:
                    row = db.execute("SELECT id FROM budgetGroup WHERE name = ? AND NOT isDeleted",
                                     (name,)).fetchone()
                if row:
                    return row[0]
            return None
        return self.until(found, f"the group {name!r} in the app's data")

    def budget(self, name):
        """A budget's row in the sidebar, a button that says its name, then
        what's left."""
        def row():
            hits = [e for e in self.main.all("push button", starts=name + " ") if e.showing]
            if len(hits) > 1:
                raise ScreenError(f"{len(hits)} budgets are named {name!r}")
            return hits[0] if hits else None
        return self.until(row, f"the budget {name!r} in the sidebar")

    def has_budget(self, name):
        return any(e.showing for e in self.main.all("push button", starts=name + " "))

    def budget_open(self):
        """Whether a budget is what shows on the right, not a group's page:
        a budget's row in the sidebar is picked."""
        return any(e.showing and e.selected and "$" in e.words for e in self.main.all("push button"))

    # A budget's transactions

    def entries(self):
        """The open budget's transactions, top to bottom, each as the texts
        its row shows: its date, merchant, any note, who added it, its
        source and its amount."""
        rows = []
        for button in self.main.all("push button"):
            parts = [label.words for label in button.all("label") if label.words]
            if button.showing and len(parts) >= 4 and _looks_like_a_date(parts[0]):
                rows.append(parts)
        return rows

    def entry(self, merchant):
        """A transaction's row, the button that opens it."""
        def row():
            hits = [b for b in self.main.all("push button")
                    if b.showing and any(label.words == merchant for label in b.all("label"))
                    and _looks_like_a_date(next((label.words for label in b.all("label")), ""))]
            if len(hits) > 1:
                raise ScreenError(f"{len(hits)} transactions are from {merchant!r}")
            return hits[0] if hits else None
        return self.until(row, f"the transaction from {merchant!r}")

    def sidebar(self):
        """The sidebar's lines, top to bottom: each group's name in capitals,
        and each budget's row, its name then what's left."""
        lines = []
        for button in self.main.all("push button"):
            words = button.words
            if not button.showing or words in ("⋯", "Add Budget", "More", "Sign in", "Account", "Sync") \
                    or words.endswith("budgets"):
                continue
            parts = [label.words for label in button.all("label") if label.words]
            if parts and len(parts) >= 4 and _looks_like_a_date(parts[0]):
                continue  # a transaction's row, on the open budget's page
            if words.isupper() or "$" in words:
                lines.append(words)
        return lines

    def budgets_in(self, group):
        """The budgets' rows under a group's name in the sidebar."""
        lines = self.sidebar()
        start = lines.index(group.upper()) + 1
        rows = []
        for line in lines[start:]:
            if line.isupper() and "$" not in line:
                break
            rows.append(line)
        return rows

    def menu_items(self, menu):
        """The words of an open menu's items, top to bottom."""
        last = []
        def read():
            # Sync can redraw a menu between fetching its children and reading
            # their labels, and a slow machine fills a menu an item at a time.
            # So the words count once two reads in a row agree. Retry the read
            # on the current tree, never an action.
            menu.node.clear_cache()
            words = [e.words for e in menu.all("menu item") if e.showing]
            if not words or not all(words):
                return None
            agreed = words == last[-1:][0] if last else False
            last[:] = [words]
            return words if agreed else None
        return self.until(read, "the open menu's words")

    def question(self):
        """The words of the question in front, such as a delete's: its title
        and what it says, as GTK shows them, one under the other."""
        self.until(lambda: len(self.windows()) > 1, "a question")
        return self.until(lambda: self.texts(self.front)[0], "the question's words").replace("\n\n", " ")

    def open_menu(self, button):
        """Presses a button that opens a menu, such as More or a group's ⋯,
        until its items show, and gives it back for `pick`. A press as a
        window first draws can be lost, so a second one follows, but only
        when no menu is open at all: on GTK each press adds a menu of its own,
        and a second press over an open one leaves two. A sync redraws an
        open menu's items, and for a moment it has none, so the menu itself
        is what says it is open, not its items.

        A menu left open in any copy of the app keeps every other copy's
        menus from opening on the test display, so those are closed first."""
        close_open_menus()
        button.press()
        # Listed as soon as it's pressed: a menu that opens only after this
        # step gives up must still be closed before the next one opens.
        _OPEN_MENUS.append((self, button))
        try:
            self.until(lambda: _menu_open(button), "the menu to open", wait=4)
        except ScreenError:
            if not _menu_open(button):
                button.press()
        self.until(lambda: _has_items(button), f"{button!r}'s menu to open")
        return button

    def close_menu(self, button):
        """Closes the open menu of `button` without picking anything, as
        Escape does, and waits until no menu shows in this app. That is read
        from the app's windows, not only through the button: a sync can
        replace the button while its menu stays open, and the old button then
        finds no menu (ops#452). On a slow machine Escape can come before the
        menu has the keyboard, so it is sent again."""
        def gone():
            return not _menu_open(button) and not self.showing_menus()
        for _ in range(3):
            if gone():
                break
            self.key("Escape")
            try:
                self.until(gone, "the menu to close", wait=3)
                break
            except ScreenError:
                pass
        else:
            self.until(gone, f"{button!r}'s menu to close")
        _forget_menu(button)

    def showing_menus(self):
        """Every menu showing in this app's windows, read fresh from its root."""
        root = self._root()
        if root is None:
            return []
        try:
            return [menu for menu in Element(self, root).all("menu") if menu.showing]
        except Exception as error:
            if _absent(error):
                return []
            raise

    def group_menu(self, name):
        """Opens a group's ⋯ menu, and gives back its button for `pick`."""
        return self.open_menu(self.near("push button", "⋯", to=self.group(name)))

    def pick(self, words, menu):
        """Presses the item saying `words` in the open menu of `menu`, which
        closes it. A sync can rebuild the open menu between finding the item
        and pressing it, and the old item then has no press. That item is
        found again. An app that does not answer still fails here."""
        for attempt in range(3):
            item = self.find("menu item", words, within=menu)
            try:
                Atspi.Action.do_action(item.node, 0)
                break
            except GLib.GError as error:
                if attempt == 2 or not any(gone in str(error) for gone in _REPLACED):
                    raise self.failure(f"the app stopped answering when asked to press {words!r} ({error})") from None
        self.settle()
        _forget_menu(menu)

    # Keys and lists

    def bring_to_front(self):
        """Returns to this app from another window, without pressing Sync."""
        self._focus_front()
        self.settle()

    def key(self, *keys):
        """Keys pressed in the window in front, as a person types them."""
        self._focus_front()
        subprocess.run(["xdotool", "key", "--clearmodifiers", *keys], check=True)
        self.settle()

    def typing(self, text):
        """Keys typed in the window in front, one keystroke each, as a person
        types: into whatever has the keyboard, unlike `Element.type`, which
        replaces a text box's words through the accessibility tree."""
        self._focus_front()
        subprocess.run(["xdotool", "type", "--clearmodifiers", "--delay", "20", text], check=True)
        self.settle()

    def copy(self, text):
        """Puts `text` on the clipboard, as copying it elsewhere does."""
        subprocess.run(["xclip", "-selection", "clipboard", "-in"], input=text.encode(), check=True)

    def keyboard_to(self, box):
        """Puts the real keyboard in the text box `box` itself: asks GTK for
        the focus, then Tabs to it when GTK does not oblige, checking the box
        and not a lookalike. No coordinates are used."""
        self.bring_to_front()
        if not box.focused:
            try:
                Atspi.Component.grab_focus(box.node)
            except Exception:
                pass
        for _ in range(60):
            if box.focused:
                return box
            self.key("Tab")
        raise self.failure(f"Tab did not reach {box!r}")

    def paste(self, text, into):
        """Copies `text`, puts the keyboard in the text box `into`, selects
        what it holds and presses Ctrl+V, as a person pastes over a field.
        Gives the box back."""
        self.copy(text)
        self.keyboard_to(into)
        self.key("ctrl+a")
        self.key("ctrl+v")
        return into

    def _focus_front(self):
        # The test display has no window manager to give the window in front
        # the keyboard, so it's given here: the app's newest window showing.
        ids = subprocess.run(["xdotool", "search", "--onlyvisible", "--pid", str(self.pid)],
                             capture_output=True, text=True).stdout.split()
        # Windows, not a menu's or a list's popup, which has no name.
        named = [i for i in ids if subprocess.run(["xdotool", "getwindowname", i], capture_output=True,
                                                  text=True).stdout.strip()]
        if named:
            subprocess.run(["xdotool", "windowfocus", "--sync", max(named, key=int)], check=False)

    def choose(self, words, list_box):
        """Opens a drop-down list such as a level list, and chooses `words` by
        the keyboard: Home to the top, Down to it, Return. The list's words
        are read from the tree first, and the choice is checked in it after.
        (Where the keyboard starts in an opened list isn't what the tree
        reports, so no step leans on it.)"""
        toggle, names = self._open_list(list_box)
        if words not in names:
            subprocess.run(["xdotool", "key", "Escape"], check=True)
            raise ScreenError(f"{words!r} isn't offered. The list says {names}")
        for key in ["Home"] + ["Down"] * names.index(words) + ["Return"]:
            subprocess.run(["xdotool", "key", key], check=True)
            time.sleep(0.3)
        self.settle()
        self.until(lambda: toggle.words == words or list_box.words == words, f"the list to say {words!r}")

    def _open_list(self, list_box):
        """Opens a drop-down list. Gives back its toggle and the words of its
        choices, in order, read from the tree."""
        toggle = list_box.all("toggle button")[0] if list_box.role == "combo box" else list_box
        # The keyboard goes to this copy's window first. Once the list is open
        # its keys go on there, never to the list's own popup window.
        self._focus_front()
        toggle.press()

        def open_items():
            lists = [e for e in Element(self, self._root()).all("list") if e.showing]
            if not lists:
                return None
            return [Element(self, lists[-1].node.get_child_at_index(i))
                    for i in range(lists[-1].node.get_child_count())]

        items = self.until(open_items, "the list to open")
        names = [" ".join(label.words for label in item.all("label")) for item in items]
        return toggle, names

    def offered(self, list_box):
        """A drop-down list's choices, in order, read with it open. Escape then
        closes it, choosing nothing."""
        _, names = self._open_list(list_box)
        subprocess.run(["xdotool", "key", "Escape"], check=True)
        self.settle()
        return names

    def calendar(self, within):
        """A date's calendar, the part that takes the keyboard for its days.
        GTK 4.14 gives it no role of its own, so it's the nearest part around
        its Previous month that can take the keyboard."""
        node = self.button("Previous month", within=within).node.get_parent()
        while node is not None and not node.get_state_set().contains(Atspi.StateType.FOCUSABLE):
            node = node.get_parent()
        return Element(self, node)

    # Steps many tests take, done as a person does them

    def new_group(self, name):
        """More, New Group…, its name, Add."""
        more = self.open_menu(self.button("More", within=self.main))
        self.pick("New Group…", more)
        sheet = self.wait_for_window(2, "the New Group sheet")
        self.field("Name", sheet).type(name)
        self.button("Add", within=sheet).press()
        self.wait_for_window(1, "the New Group sheet to close")
        self.group(name)

    def new_budget(self, name, amount, group=None):
        """Add Budget, its name and monthly amount, its group when one is
        given, Add. Saving opens it."""
        # The sidebar's, beside More: with no budgets yet, the page has one too.
        self.near("push button", "Add Budget", to=self.button("More", within=self.main)).press()
        sheet = self.wait_for_window(2, "the New Budget sheet")
        self.field("Name", sheet).type(name)
        self.field("Each month", sheet).type(amount)
        if group is not None:
            groups = [e for e in sheet.all("combo box") if e.showing]
            if groups and groups[0].words != group:
                self.choose(group, groups[0])
        self.button("Add", within=sheet).press()
        self.wait_for_window(1, "the New Budget sheet to close")
        self.until(lambda: self.budget(name).selected, f"{name!r} to open")

    def add_entry(self, merchant, amount, note=None):
        """Add on the open budget, then the merchant and amount, Add. It's
        dated today."""
        self.button("Add", within=self.main).press()
        sheet = self.wait_for_window(2, "the New transaction sheet")
        self.field("Merchant", sheet).type(merchant)
        self.field("Amount", sheet).type(amount)
        if note is not None:
            self.field("Note", sheet).type(note)
        self.button("Add", within=sheet).press()
        self.wait_for_window(1, "the New transaction sheet to close")

    def delete_entry(self, merchant):
        """Opens a transaction, Delete…, then Delete in the question."""
        self.entry(merchant).press()
        editor = self.wait_for_window(2, f"{merchant} to open")
        self.button("Delete…", within=editor).press()
        self.answer("Delete")
        self.until(lambda: len(self.windows()) == 1, "the transaction to close")
        self.until(lambda: all(row[1] != merchant for row in self.entries()), f"{merchant} to go")

    # Statements

    def write_file(self, name, text):
        """A file in this copy's home, where the app may open it."""
        path = os.path.join(self.home, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    def pick_file(self, path):
        """In the open file dialog: Ctrl+L for a path, the path, Open."""
        dialog = self.until(lambda: next((w for w in self.windows() if w.role == "dialog"), None),
                            "the file dialog")
        self._focus_front()
        subprocess.run(["xdotool", "key", "ctrl+l"], check=True)
        box = self.until(lambda: next((e for e in dialog.all("text") if e.showing), None), "the path box")
        box.type(path)
        self.button("Open", within=dialog).press()
        # What comes next, a review or a problem, is a window too, so the
        # dialog is known by its Open.
        self.until(lambda: not any(w.all("push button", "Open") for w in self.windows()), "the file dialog to close")

    def open_statement(self, path):
        """Import statement on the open budget, then the file. Gives back the
        review's window."""
        self.button("Import statement", within=self.main).press()
        self.pick_file(path)
        return self.until(lambda: next((w for w in self.windows()[1:]
                                        if any(t.startswith("Import a statement into") for t in self.texts(w))),
                                       None), "the review to open")

    STATUSES = ("Matched to entry", "Will be added", "Already imported", "Needs a budget")

    def review_rows(self, review):
        """The review's lines: date, name, the bank's words, amount, status.
        The counts across the top use the same words, but no date."""
        texts = self.texts(review)
        return [texts[i - 4:i + 1] for i, t in enumerate(texts)
                if t in self.STATUSES and i >= 4 and _looks_like_a_date(texts[i - 4])]

    def review_counts(self, review):
        """The counts across the top: {"Matched": 1, "To add": 2, ...}."""
        texts = self.texts(review)
        counts = {}
        for label in ("Matched", "To add", "Already imported", "Needs a budget"):
            for i, t in enumerate(texts[:-1]):
                if t == label and texts[i + 1].isdigit():
                    counts[label] = int(texts[i + 1])
                    break
        return counts

    def line_lists(self, review, bank_words):
        """The lists on the line with the bank's words, left to right: a
        money-in line's kind list (Income, Refund, ...) and then its budget
        list; a money-out line's budget list alone."""
        label = self.find("label", bank_words, within=review)
        def lists():
            node = label.node
            while node is not None:
                hits = [e for e in Element(self, node).all("combo box") if e.showing]
                if hits:
                    return hits
                node = node.get_parent()
            return None
        return self.until(lists, f"the lists on the line saying {bank_words!r}")

    def file_line(self, review, bank_words, budget):
        """Chooses a budget for the line with the bank's words, in its list,
        the rightmost one on the line."""
        self.choose(budget, self.line_lists(review, bank_words)[-1])

    def kind_list(self, review, bank_words):
        """A money-in line's kind list, which says its chosen kind and is
        described as Money in for a screen reader, or None when the line is
        money out and has none."""
        lists = [e for e in self.line_lists(review, bank_words) if e.value == "Money in"]
        return lists[0] if lists else None

    def answer(self, button):
        """Presses `button` in the question in front, such as "Delete"."""
        count = self.until(lambda: len(self.windows()) if len(self.windows()) > 1 else None, "a question")
        self.button(button, within=self.front).press()
        self.until(lambda: len(self.windows()) < count, "the question to close")

    def sign_up(self, name, server=None):
        """Makes a fresh account on staging for this copy, as a person does:
        Sign in, Create an account, an email and a password, then the emailed
        code. Signed in afterwards. Gives back the email. `server` is an
        address that passes on to staging, such as a HoldingServer's."""
        self.button("Sign in", within=self.main).press()
        return self.sign_up_on_sheet(name, server=server)

    def sign_up_on_sheet(self, name, server=None):
        """Makes a fresh account on the account sheet something opened, and
        confirms its email with the code. Signed in afterwards."""
        self.sign_up_unconfirmed(name, server=server)
        self.confirm_on_sheet()
        return self.email

    def sign_up_unconfirmed(self, name, server=None):
        """Makes a fresh account and stops before the code: signed in, with
        the email not yet confirmed, the sheet asking for the code."""
        slug = "".join(ch for ch in name.lower() if ch.isalnum())
        self.email = f"linux-{RUN}{next(_ACCOUNT_NUMBERS)}-{slug}@example.com"
        self.password = secrets.token_urlsafe(18)
        self.server = server
        if len(self.windows()) < 2:
            self.button("Sign in", within=self.main).press()
        sheet = self.wait_for_window(2, "the account sheet")
        if server or SERVER_OVERRIDE:
            self.field("Server", sheet).type(server or STAGING)
        self.button("Create an account", within=sheet).press()
        self.wait_shows("Confirm password")
        sheet = self.front
        self.asked_at = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=2)
        self.field("Email", sheet).type(self.email)
        self.field("Password", sheet).type(self.password)
        self.field("Confirm password", sheet).type(self.password)
        self.button("Create account", within=sheet).press()
        self.wait_shows("Confirm your email")
        _ACCOUNTS[name.lower()] = (self.email, self.password)
        return self.email

    def confirm_on_sheet(self):
        """Types the emailed code on the sheet asking for it, then Done."""
        self.wait_shows("Confirm your email")
        self.field("Code", self.front).type(emailed_code(self.email, self.asked_at, getattr(self, "server", None)))
        self.button("Confirm", within=self.front).press()
        self.wait_shows("Your email is confirmed.")
        self.button("Done", within=self.front).press()
        self.wait_for_window(1, "the account sheet to close")
        self.button("Sync", within=self.main)

    def sign_in_as(self, name):
        """Signs this copy in to the person's account for this run, whichever
        test asks first. Signed in, with their groups synced."""
        self.button("Sign in", within=self.main).press()
        return self.sign_in_on_sheet(name)

    def sign_in_on_sheet(self, name):
        """Signs in on the account sheet something else opened, such as the
        invitation page's Sign in…, to the person's account for this run."""
        self.email, self.password = account(name)
        sheet = self.wait_for_window(2, "the account sheet")
        if SERVER_OVERRIDE:
            self.field("Server", sheet).type(STAGING)
        self.field("Email", sheet).type(self.email)
        self.field("Password", sheet).type(self.password)
        self.button("Sign in", within=sheet).press()
        # Signed in to a confirmed account, the sheet closes by itself.
        self.wait_for_window(1, "the account sheet to close")
        self.button("Sync", within=self.main)
        self.sync()
        return self.email

    def sign_out(self):
        """Account, then Sign out. Signed out afterwards, with the sheet
        closed."""
        self.button("Account", within=self.main).press()
        sheet = self.wait_for_window(2, "the account sheet")
        self.button("Sign out", within=sheet).press()
        self.until(lambda: len(self.windows()) == 1 or self.shows("Sign in", within=self.front, role="push button"),
                   "signing out")
        if len(self.windows()) > 1:
            self.button("Cancel", within=self.front).press()
            self.wait_for_window(1, "the account sheet to close")
        self.button("Sign in", within=self.main)

    def remove_group(self, name):
        """Takes a group a test made off this person's computer and, for its
        owner, off the server: Delete… where they may, else Leave…. For a
        test's clean-up."""
        try:
            self._remove_group(name)
        except Exception:
            # The group is still on the server, on its owner's account and on
            # every member's. Later tests get fresh accounts, not those.
            spend_accounts()
            raise

    def _remove_group(self, name):
        # A sync can replace GTK nodes while a scan reads them. Retry a
        # failed scan instead of turning a stale accessibility object into a
        # cleanup failure. The tuple makes an absent thing a completed scan.
        # The groups are listed only beside the budgets. A test that ends on
        # another page, such as an extension's, goes back there first, or
        # the group looks gone and stays on the account.
        on_rail, = self.until(lambda: (self.shows("Budget", role="push button", within=self.main),),
                              "the rail's Budget button, or none")
        if on_rail:
            self.button("Budget", within=self.main).press()
            self.settle()
        present, = self.until(lambda: (self.shows(name.upper(), within=self.main),),
                              f"{name!r}'s presence before cleanup")
        if not present:
            return
        menu = self.group_menu(name)
        items = self.menu_items(menu)
        if "Delete…" in items:
            self.pick("Delete…", menu)
            self.answer("Delete")
        elif "Leave…" in items:
            self.pick("Leave…", menu)
            self.answer("Leave")
        else:
            raise self.failure(f"{name!r}'s menu offers neither Delete nor Leave")
        self.until(lambda: not self.shows(name.upper(), within=self.main), f"{name!r} to go")
        self.sync()

    def sync(self):
        """The Sync button, then waits until it's done. While it runs, the
        button still says "Sync" and is greyed, and a slow network can keep
        it there past the usual wait."""
        # A sync already running, such as the one a sign-in or a change
        # starts by itself, greys Sync, and a press then does nothing, even
        # one made the moment Sync looked ready. Press until one starts a
        # sync, so it carries every change made so far.
        self.until(lambda: self.button("Sync", within=self.main).press(does_nothing=None),
                   "a press of Sync to start a sync", wait=60)
        time.sleep(1)

        def done():
            for button in self.main.all("push button"):
                if button.showing and button.words in ("Sync", "Sync failed"):
                    if button.words == "Sync failed":
                        raise ScreenError("the sync failed: " + " ".join(self.texts(self.main)[-3:]))
                    return button.enabled
            return False

        self.until(done, "the sync to finish", wait=60)
        self.settle()

    def invite(self, group, my_name, email, their_name, level=None, history=None):
        """Send an addressed invitation through the real email form."""
        menu = self.group_menu(group)
        self.pick("Share…", menu)
        sheet = self.wait_for_window(2, "the Share sheet")
        self.field("Their email", sheet).type(email)
        self.field("Their name", sheet).type(their_name)
        self.field("Your name", sheet).type(my_name)
        if level is not None:
            levels = [e for e in sheet.all("combo box") if e.showing][0]
            if levels.words != level:
                self.choose(level, levels)
        if history is not None:
            self.choose(history, [e for e in sheet.all("combo box") if e.showing][1])
        self.button("Send Invite", within=sheet).press()
        self.button("Done", within=self.front).press()
        self.wait_for_window(1, "the Share sheet to close")

    def legacy_invite(self, group, my_name, level="Add", history="all"):
        """Fixture for an already-sent legacy link, through the public API.
        This does not stand in for the email form's UI tests."""
        from legacy_invite_fixture import create_legacy_invite
        self.sync()
        link = create_legacy_invite(STAGING, self.email, self.password, group, my_name, level, history)
        self.sync()
        return link

    def invitation_button(self, group, action):
        """Accept or Reject beside an invited group's muted sidebar name."""
        return self.near("push button", action, to=self.find("label", group.upper(), within=self.main))

    def accept_invitation(self, group):
        """Accept the invited group, then wait until it is a joined group."""
        self.invitation_button(group, "Accept").press()
        self.group(group)

    def reject_invitation(self, group):
        """Reject the invited group and confirm the question."""
        self.invitation_button(group, "Reject").press()
        self.answer("Reject")
        self.wait_gone(group.upper(), within=self.main)

    def set_level(self, group, person, level):
        """On the group's page, the level list on the person's row, then
        `level`, then a sync so it reaches the server."""
        self.group(group).press()
        self.sync()
        row_label = self.find("label", person, within=self.main)
        self.choose(level, self.near("combo box", None, to=row_label))
        self.sync()

    def join(self, link, my_name):
        """More, Join a Group…, the link and this person's name, Join."""
        more = self.open_menu(self.button("More", within=self.main))
        self.pick("Join a Group…", more)
        sheet = self.wait_for_window(2, "the Join a Group sheet")
        self.field("Invite link", sheet).type(link)
        self.field("Your name", sheet).type(my_name)
        self.until(lambda: self.button("Join", within=sheet).enabled, "Join to light")
        self.button("Join", within=sheet).press()
        self.wait_for_window(1, "the Join a Group sheet to close")

    def delete_group(self, name):
        """The group's ⋯, Delete…, then Delete in the question."""
        menu = self.group_menu(name)
        self.pick("Delete…", menu)
        self.answer("Delete")
        self.until(lambda: not self.shows(name.upper(), within=self.main), f"{name!r} to go")

    # A group's page

    LEVELS = ("Owner", "Admin", "Manage", "Add", "View")

    def person(self, name):
        """A person's row on the open group's page, such as "Robin (you)": the
        smallest part of the window holding their name and their level, a list
        where this person may change it, else a label."""
        def row():
            label = next((e for e in self.main.all("label", name) if e.showing), None)
            node = label.node.get_parent() if label else None
            while node is not None:
                part = Element(self, node)
                if part.all("combo box") or any(e.words in self.LEVELS for e in part.all("label")):
                    return part
                node = node.get_parent()
            return None
        return self.until(row, f"{name}'s row on the page")

    def level(self, name):
        """A person's level on the open group's page, and whether it's a
        list: ("Add", True) for a list set to Add, ("Owner", False) for a
        label."""
        row = self.person(name)
        lists = [e for e in row.all("combo box") if e.showing]
        if lists:
            return lists[0].words, True
        return next(e.words for e in row.all("label") if e.words in self.LEVELS), False

    def level_list(self, name):
        return next(e for e in self.person(name).all("combo box") if e.showing)

    def offered(self, list_box):
        """What a drop-down list offers, top to bottom, read with it open and
        then closed again without a choice."""
        def showing():
            return [e for e in Element(self, self._root()).all("list") if e.showing]

        before = len(showing())
        self._focus_front()
        list_box.all("toggle button")[0].press()
        self.until(lambda: len(showing()) > before, "the list to open")
        items = showing()[-1]
        names = [" ".join(label.words for label in Element(self, items.node.get_child_at_index(i)).all("label"))
                 for i in range(items.node.get_child_count())]
        subprocess.run(["xdotool", "key", "Escape"], check=True)
        self.until(lambda: len(showing()) == before, "the list to close")
        return names


def _record_browser(home):
    """In place of a browser and a mail program, a program that writes down
    each link it is handed, set as the home's https, http and mailto handler. The app opens links as
    on any desktop, and nothing leaves the container."""
    apps = os.path.join(home, ".local/share/applications")
    os.makedirs(apps, exist_ok=True)
    recorder = os.path.join(home, "record-link")
    with open(recorder, "w") as f:
        f.write('#!/bin/sh\nprintf "%s\\n" "$1" >> "' + os.path.join(home, "opened-links") + '"\n')
    os.chmod(recorder, 0o755)
    with open(os.path.join(apps, "wellspent-test-browser.desktop"), "w") as f:
        f.write("[Desktop Entry]\nType=Application\nName=Test browser\n"
                f"Exec={recorder} %u\nMimeType=x-scheme-handler/https;x-scheme-handler/http;x-scheme-handler/mailto;\n")
    config = os.path.join(home, ".config")
    os.makedirs(config, exist_ok=True)
    with open(os.path.join(config, "mimeapps.list"), "w") as f:
        f.write("[Default Applications]\nx-scheme-handler/https=wellspent-test-browser.desktop\n"
                "x-scheme-handler/http=wellspent-test-browser.desktop\n"
                "x-scheme-handler/mailto=wellspent-test-browser.desktop\n")


def _read(path):
    try:
        with open(path) as f:
            return f.read().strip() or None
    except OSError:
        return None


def _child_named(parent, name):
    """The process called `name` started under `parent`, at any depth."""
    children = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            with open(f"/proc/{entry}/stat") as f:
                fields = f.read().rsplit(")", 1)[1].split()
            with open(f"/proc/{entry}/comm") as f:
                comm = f.read().strip()
        except OSError:
            continue
        children.setdefault(int(fields[1]), []).append((int(entry), comm))
    stack = [parent]
    while stack:
        for pid, comm in children.get(stack.pop(), []):
            if comm == name[:15]:
                return pid
            stack.append(pid)
    return None


_bus = None


def _accessibility_bus():
    """The accessibility bus of the tests' own session, which every copy of
    the app is shown on."""
    global _bus
    if _bus is None:
        _bus = subprocess.run(["dbus-send", "--session", "--dest=org.a11y.Bus", "--print-reply=literal",
                               "/org/a11y/bus", "org.a11y.Bus.GetAddress"],
                              capture_output=True, text=True, check=True).stdout.strip()
    return _bus


# MARK: - Accounts on staging
#
# Each run makes fresh accounts, linux-<run>-<name>@example.com, and reads the
# code staging emails them from its test mailbox. The mailbox's token comes
# from the environment only, never a file in the repository or a command line.

SERVER_OVERRIDE = (os.environ.get("WELLSPENT_UI_SERVER_URL") or os.environ.get("WELLSPENT_UI_SERVER") or "").rstrip("/") or None
if SERVER_OVERRIDE:
    _server = urllib.parse.urlparse(SERVER_OVERRIDE)
    if not (_server.scheme in ("http", "https") and _server.hostname in ("localhost", "127.0.0.1", "::1")):
        raise ValueError("Server override must be a loopback test server")
STAGING = SERVER_OVERRIDE or "https://staging.wellspent.space"
# A server with plans on, which holds an account to the free plan (PLAN-18).
# The fixture starts one beside the first. Real staging has plans on itself.
PLANS_SERVER = (os.environ.get("WELLSPENT_UI_PLANS_SERVER_URL") or "").rstrip("/") or (
    None if SERVER_OVERRIDE else STAGING)
MAILBOX_TOKEN = os.environ.get("WELLSPENT_UI_TEST_MAILBOX_TOKEN") or None
RUN = f"{datetime.datetime.now():%m%d%H%M%S}{secrets.token_hex(2)}"
# Every account in a run has an address of its own.
_ACCOUNT_NUMBERS = itertools.count(1)
# Each person's account, made once per run and signed into after that, since
# staging limits how many accounts one computer may make in an hour.
_ACCOUNTS = {}

# The menus a step opened and has not closed yet, as (app, button): see
# `App.open_menu`.
_OPEN_MENUS = []
# Every copy of the app launched in this run, so a menu one of them left open
# is found even when no step remembers opening it.
_LAUNCHED = []


def _menu_open(button):
    # The tree caches a button's children from before its menu existed, so
    # the cache is cleared on every look.
    try:
        button.node.clear_cache()
        return any(e.showing for e in button.all("menu"))
    except Exception:
        return False


def _has_items(button):
    try:
        button.node.clear_cache()
        return any(e.showing for e in button.all("menu item"))
    except Exception:
        return False


def _forget_menu(button):
    _OPEN_MENUS[:] = [(app, b) for app, b in _OPEN_MENUS if b is not button]


def close_open_menus():
    """Closes every menu left open, in every copy of the app: each one a step
    remembers opening, then any other still showing in a copy's windows. One
    copy's open menu keeps every copy's menus from opening (ops#452)."""
    for app, button in list(_OPEN_MENUS):
        if app.process is None or app.process.poll() is not None:
            _forget_menu(button)
            continue
        app.close_menu(button)
    for app in list(_LAUNCHED):
        if app.process is None or app.process.poll() is not None:
            continue
        if app.showing_menus():
            # No button is known, so only the app's windows say it's gone.
            app.close_menu(None)
# Names no earlier test in the run has used.
_NAME_NUMBERS = itertools.count(1)


def unique(name):
    """A group's name no other test in this run uses: "Home 3"."""
    return f"{name} {next(_NAME_NUMBERS)}"


def needs_accounts(test):
    """Skips a test that makes accounts when there's no mailbox to read their
    codes from, as for a pull request from a fork."""
    if MAILBOX_TOKEN is None:
        test.skipTest("no WELLSPENT_UI_TEST_MAILBOX_TOKEN, so no account can be made")


def emailed_code(address, after, server=None):
    """The code `server`, staging unless named, emailed `address` after `after`
    (a UTC time), read from the test mailbox. Waits for it, since the email goes
    out just after the answer."""
    url = f"{server or STAGING}/test/mailbox?address={urllib.parse.quote(address, safe='')}"
    # Named, since the site's front door turns away Python's own unnamed requests.
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {MAILBOX_TOKEN}",
                                                   "User-Agent": "WellSpent-Linux-UI-tests"})

    def code():
        try:
            with urllib.request.urlopen(request, timeout=10) as answer:
                mail = json.load(answer)
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise
        sent = datetime.datetime.fromisoformat(mail["sentAt"].replace("Z", "+00:00"))
        return mail.get("code") if sent >= after else None

    deadline = time.monotonic() + WAIT
    while time.monotonic() < deadline:
        found = code()
        if found:
            return found
        time.sleep(0.5)
    raise ScreenError(f"no code reached {address}'s mailbox")


def account(name):
    """A test person's sign-in, (email, password), for a test that types or
    pastes them itself. Never printed. Made the first time it's asked for
    when no earlier test in the run made it, so a test run on its own, by
    name, has it too: a run's order is not a test's setup."""
    if name.lower() not in _ACCOUNTS:
        _ACCOUNTS[name.lower()] = _confirmed_account(name)
    return _ACCOUNTS[name.lower()]


def spend_accounts():
    """Stops handing out this run's accounts: a group a test made is still on
    the server, on its owner's account and its members'. The next test that
    asks for anyone gets a fresh account. Only a failed clean-up calls this,
    so the extra accounts are rare."""
    _ACCOUNTS.clear()


def _confirmed_account(name):
    """A fresh account for `name`, made through the server's API rather than
    a window, and confirmed with the code its mailbox gets: the same account
    `App.sign_up` makes, as (email, password)."""
    slug = "".join(ch for ch in name.lower() if ch.isalnum())
    email = f"linux-{RUN}{next(_ACCOUNT_NUMBERS)}-{slug}@example.com"
    password = secrets.token_urlsafe(18)
    asked = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=2)
    session = _api("POST", "signup", {"email": email, "password": password, "deviceLabel": "Linux UI tests"})
    _api("POST", "email/verify", {"code": emailed_code(email, asked)}, token=session["token"])
    return email, password


def _api(method, path, body=None, token=None):
    """One call to the server's API, as the app makes it, or raises."""
    headers = {"User-Agent": "WellSpent-Linux-UI-tests", "Accept": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    call = urllib.request.Request(f"{STAGING}/api/v2/{path}", data=data, headers=headers, method=method)
    with urllib.request.urlopen(call, timeout=30) as reply:
        raw = reply.read()
        return json.loads(raw) if raw else None


def write_plan(path, answer):
    """Writes a plan answer for `plan_file`, whole, never half written: the
    app may read it at any moment."""
    temporary = f"{path}.{secrets.token_hex(4)}"
    with open(temporary, "w") as file:
        json.dump(answer, file)
    os.replace(temporary, path)


def free_plan():
    """The free plan's answer, in the server's shape."""
    return {
        "tier": "free", "period": "none", "state": "free", "source": "none", "paidUntil": None,
        "renews": False, "nextTier": None, "limits": {"properties": 1}, "used": {"properties": 0},
        "extensionsOpen": [], "canSyncPriceLabs": False, "refreshMinutes": 60, "appleAccountToken": None,
    }


def pinned_plan(test, answer=None):
    """A plan answer file for one test, the free plan unless `answer` says
    otherwise. The test server leaves its plans off, so its free limits never
    get in another test's way; the app shows this file in their place."""
    folder = tempfile.mkdtemp(prefix="wellspent-plan-")
    test.addCleanup(shutil.rmtree, folder, True)
    path = os.path.join(folder, "plan.json")
    write_plan(path, answer or free_plan())
    return path


def _faults():
    """The requests the app's failure switch knows, read from its own
    source (`AppFaults.Operation`), so a test can't name one it ignores."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
                        "Sources", "WellSpentAppCore", "AppFaults.swift")
    with open(path) as file:
        return frozenset(re.findall(r'^\s*case \w+ = "([\w.]+)"', file.read(), re.MULTILINE))


FAULTS = _faults()


def set_test_plan(email, tier, server):
    """Gives a test account a plan on `server`, through its test mailbox's
    plan route, as a purchase would. Paid plans are active for a year."""
    body = json.dumps({"email": email, "tier": tier}).encode()
    request = urllib.request.Request(f"{server}/test/plan", data=body, method="POST", headers={
        "Authorization": f"Bearer {MAILBOX_TOKEN}", "Content-Type": "application/json",
        "User-Agent": "WellSpent-Linux-UI-tests"})
    with urllib.request.urlopen(request, timeout=30):
        pass


def launch_fresh(test, *arguments, **settings):
    """A fresh copy of the app for one test, closed and cleared when it ends.
    `settings` are `App.launch`'s: day, undo_seconds."""
    app = App()
    test.addCleanup(app.close)
    return app.launch(*arguments, **settings)


# MARK: - What the app should say
#
# The wheel's words for a day, so a test knows what to expect whatever day it
# runs. The arithmetic is the shared code's (MoneyWheel and BudgetPace in
# WellSpentAppCore): a copy, kept as small as the rules, and checked against
# the app on every run.


def days_in_month(day):
    following = (day.replace(day=28) + datetime.timedelta(days=4)).replace(day=1)
    return (following - datetime.timedelta(days=1)).day


def today(day=None):
    """The app's today: a date the test clock is on, or `day` of this month
    when the test pinned one, the month's last day for a day past its end,
    else the real today."""
    if isinstance(day, datetime.date):
        return day
    now = datetime.date.today()
    if day is None:
        return now
    return now.replace(day=min(day, days_in_month(now)))


def short_date(day):
    """A transaction's date as the app writes it in the United States: "Oct 21"."""
    return f"{day:%b} {day.day}"


def _looks_like_a_date(words):
    # "Oct 21" in the United States, "21. Okt." in Germany, "21 Oct" elsewhere.
    return any(ch.isdigit() for ch in words) and any(ch.isalpha() for ch in words) and len(words) <= 9


def dollars(cents):
    """$1060.21, as the app writes amounts."""
    sign = "-" if cents < 0 else ""
    return f"{sign}${abs(cents) // 100}.{abs(cents) % 100:02d}"


def whole_dollars(cents):
    """$1,060, as the wheel's middle writes amounts: rounded half up, with a
    comma every three digits."""
    units = (abs(cents) + 50) // 100
    sign = "-" if cents < 0 and units > 0 else ""
    return f"{sign}${units:,}"


def days_in_words(count):
    """"one day", "five days" or "12 days"."""
    words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    if not 1 <= count <= 9:
        return f"{count} days"
    return "one day" if count == 1 else f"{words[count - 1]} days"


class Wheel:
    """A budget's wheel on a day, as the app should put it in words. For a
    group's, `group=True`, with every budget in it added up, and the money
    that came in: income refills it toward full (`money_in_cents`), while
    borrowed money and savings draws are only named under it."""

    def __init__(self, name, limit_cents, spent_cents, day=None, may_edit=True, group=False,
                 money_in_cents=0, borrowed_cents=0, from_savings_cents=0):
        self.name, self.limit, self.spent, self.may_edit = name, limit_cents, spent_cents, may_edit
        self.group = group
        self.money_in = money_in_cents if group else 0
        self.borrowed, self.from_savings = borrowed_cents, from_savings_cents
        self.today = today(day)
        self.days = days_in_month(self.today)
        self.to_come = self.days - self.today.day

    @property
    def left(self):
        """The budgets less what is spent, plus money in. Below zero when over."""
        return self.limit - self.spent + self.money_in

    @property
    def is_over(self):
        return self.left < 0

    @property
    def left_shown(self):
        """What is left as the wheel says it: money in fills it to full and
        no further."""
        return self.limit if self.money_in > 0 and self.limit < self.left else self.left

    @property
    def cash_flow(self):
        return self.money_in - self.spent

    @property
    def day_line(self):
        """"October · day 21 of 31"."""
        return f"{self.today:%B} · day {self.today.day} of {self.days}"

    @property
    def middle(self):
        """The wheel's middle, top to bottom: "Left", "$517", "of $1,000"."""
        if self.group and self.money_in > 0:
            # Money in, money out, and the cash flow with a real minus sign.
            flow = self.cash_flow
            sign = "\u2212" if flow < 0 else "+" if flow > 0 else ""
            return [f"{whole_dollars(self.money_in)} in", f"{whole_dollars(self.spent)} out",
                    sign + whole_dollars(abs(flow)), "this month"]
        of = f"of {whole_dollars(self.limit)}"
        month = " this month" if self.group else ""
        if self.is_over:
            return ["Over" + month, whole_dollars(max(-self.left, 100)), of]
        return ["Left" + month, whole_dollars(self.left_shown), of]

    @property
    def expected_left(self):
        if self.is_over or self.limit <= 0:
            return None
        return (self.limit * self.to_come * 2 + self.days) // (2 * self.days)

    @property
    def figures(self):
        """Beside the wheel, in order: ("Spent", "$483.16"), then Left or
        Over, then Expected left by today when there is one."""
        figures = [("In", "+" + dollars(self.money_in))] if self.money_in > 0 else []
        figures.append(("Spent", dollars(self.spent)))
        if self.is_over:
            figures.append(("Over", dollars(-self.left)))
        else:
            figures.append(("Left", dollars(self.left_shown)))
        if self.expected_left is not None:
            figures.append(("Expected left by today", dollars(self.expected_left)))
        return figures

    @property
    def pace(self):
        """The words under the figures, or None. A group's wheel has none."""
        expected = self.expected_left
        if self.group or expected is None or self.left <= 0:
            return None
        if self.left < expected:
            runs_out = self.limit * self.today.day // self.spent
            date = self.today.replace(day=1) + datetime.timedelta(days=runs_out - 1)
            early = max(self.days - runs_out, 1)
            return (f"At this pace, {self.name} runs out around {date:%b} {date.day}, "
                    f"{days_in_words(early)} early.")
        more = self.left - expected
        if more > 0 and self.to_come < 7 and self.may_edit and (more + 50) // 100 >= 1:
            return (f"{whole_dollars(more)} more left than expected by today. "
                    "Keep this budget, or lower it for next month?")
        return None

    @property
    def note(self):
        """Under a group's figures: "Day 18 of 31. Every budget in Household, added up."."""
        ending = ", and money in." if self.money_in > 0 else "."
        return f"Day {self.today.day} of {self.days}. Every budget in {self.name}, added up{ending}"

    @property
    def covered_line(self):
        """Spent past the budgets while money in covers it, or None."""
        if self.is_over or self.spent <= self.limit:
            return None
        return f"Over the month's budgets by {dollars(self.spent - self.limit)}. Money in covers it."

    @property
    def other_money_lines(self):
        """Money that came in without refilling the wheel, one line each."""
        lines = []
        if self.borrowed > 0:
            lines.append(f"{dollars(self.borrowed)} borrowed this month")
        if self.from_savings > 0:
            lines.append(f"{dollars(self.from_savings)} from savings this month")
        return lines

    @property
    def row(self):
        """A budget's row in the sidebar: its words, and what it says to a
        screen reader."""
        if self.is_over:
            return f"{self.name} {dollars(self.spent - self.limit)} over", "Over budget"
        used = 0 if self.limit <= 0 else min(max(self.spent * 100 // self.limit, 0), 100)
        return f"{self.name} {dollars(self.left)}", f"{used} percent used"
