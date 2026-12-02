import QtQuick
import Quickshell
import Quickshell.Io

// A Process whose every run settles exactly once, through settled(), however
// it ends:
// - it exits: settled(exitCode, timedOut);
// - it never starts: Quickshell then reports only running going false, with
//   neither started nor exited, so a caller waiting on exited would wait for
//   good. That run settles with exit code -1;
// - it outlives its deadline. The command runs under bin/mma-supervise, which
//   gives each run a process group of its own and owns it: at `deadline`
//   seconds every process in it (bash, its subshells, every curl) gets SIGTERM,
//   and the run exits 124 once the command is gone. If it is still there
//   `killAfter` seconds later, the run exits 137 and the whole group gets
//   SIGKILL. Should even that not end the run, the watchdog here settles it as
//   timed out, and kills the supervisor.
// Whatever the run left behind is ended by the supervisor's own guard, a member
// of the run's group, as soon as the supervisor is gone, however it went: it
// exited, it was killed by the watchdog, or Qt killed it because this object
// was destroyed (plugin unloaded, shell stopped) or the shell itself went. So
// nothing here ever signals a process group, or a process id once its process
// may have been reaped: only the supervisor, through Quickshell, while it runs.
// A run that has settled is over for its caller: whatever it reports later
// (a late exit, its output) is ignored, and a timed-out run's output is never
// to be parsed: it may be cut anywhere. Start runs with launch(), never by
// setting command or running directly.
Process {
  id: proc

  // Seconds a run may take in all, whatever its parts do.
  property int deadline: 300
  property int killAfter: 5
  // The current run, and the last one settled.
  property int run: 0
  property int settledRun: 0
  // A run the watchdog gave up on: settled while it may still be running.
  property int abandonedRun: 0

  readonly property string supervisor: decodeURIComponent(String(Qt.resolvedUrl("bin/mma-supervise")).replace(/^file:\/\//, ""))

  signal settled(int exitCode, bool timedOut)
  // An abandoned run is finally gone. A queue that would not start the next run
  // while `running` was still true restarts from here.
  signal released()

  running: false
  command: []

  function launch(argv) {
    proc.run++
    proc.command = ["/usr/bin/bash", proc.supervisor, String(proc.deadline), String(proc.killAfter)].concat(argv)
    proc.watchdog.restart()
    proc.running = true
  }

  function settle(r, exitCode, timedOut) {
    if (r !== proc.run || proc.settledRun === r) return
    proc.settledRun = r
    proc.watchdog.stop()
    proc.settled(exitCode, timedOut)
  }

  onExited: function(exitCode, exitStatus) {
    // A crashed process has no exit code worth reading (0 is QProcess.NormalExit).
    // The supervisor never crashes of its own accord: only a kill from outside.
    var code = exitStatus === 0 ? exitCode : -1
    proc.settle(proc.run, code, code === 124 || code === 137)
  }

  onRunningChanged: {
    if (proc.running) return
    var r = proc.run
    // After a real exit, exited came first and settled this run already.
    Qt.callLater(function() {
      proc.settle(r, -1, false)
      if (proc.abandonedRun === r && !proc.running) proc.released()
    })
  }

  // Process takes no children, so the timer is held in a property.
  property Timer watchdog: Timer {
    interval: (proc.deadline + proc.killAfter + 5) * 1000
    onTriggered: {
      // The supervisor, still running and so not yet reaped: its guard then
      // ends the rest of the run's group.
      if (proc.running) proc.signal(9)
      proc.abandonedRun = proc.run
      proc.settle(proc.run, 137, true)
    }
  }
}
