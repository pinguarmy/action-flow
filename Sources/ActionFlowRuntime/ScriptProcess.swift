import Darwin
import Foundation
import ActionFlowCore

/// An opted-in shell script in its own process group. Output is discarded, and the environment is small
/// rather than a copy of the app's. A time limit is not a sandbox: scripts run with the user's authority
/// and can deliberately leave the group or launch other services.
final class ScriptProcess {
    private let pid: pid_t
    private var reaped = false

    init(script: String) throws {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw RuntimeError("Could not initialize script process attributes.") }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw RuntimeError("Could not initialize script file actions.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw RuntimeError("Could not isolate the script process group.")
        }
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            guard posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0) == 0 else {
                throw RuntimeError("Could not redirect script input and output.")
            }
        }
        let arguments: [UnsafeMutablePointer<CChar>?] = ["/bin/zsh", "-f", "-c", script].map { strdup($0) }
        let environment: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(NSHomeDirectory())", "LANG=en_US.UTF-8"].map { strdup($0) }
        defer { (arguments + environment).forEach { free($0) } }
        guard (arguments + environment).allSatisfy({ $0 != nil }) else {
            throw RuntimeError("Could not allocate the script process arguments.")
        }
        var child: pid_t = 0
        let result = posix_spawn(&child, "/bin/zsh", &actions, &attributes, arguments + [nil], environment + [nil])
        guard result == 0 else {
            throw RuntimeError(LocalizableMessage("Could not start the shell script, POSIX error %lld.", .number(Int(result))))
        }
        pid = child
    }

    /// The wait status once the shell exited, or nil while it runs.
    func poll() throws -> Int32? {
        guard !reaped else { return 0 }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == 0 { return nil }
        if result == pid { reaped = true; return status }
        if errno == EINTR { return nil }
        throw RuntimeError(LocalizableMessage("Could not read the shell script's exit status, POSIX error %lld.", .number(Int(errno))))
    }

    /// Ends the script and its descendants, even when the shell itself already exited. Only the group
    /// created here is targeted, never a user application.
    func terminateGroup() {
        kill(-pid, SIGKILL)
        guard !reaped else { return }
        reaped = true
        // Reaping is the only blocking wait.
        DispatchQueue.global(qos: .utility).async { [pid] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        }
    }
}
