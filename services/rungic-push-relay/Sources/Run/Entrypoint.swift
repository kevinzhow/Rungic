import Foundation
import Logging
import RungicPushRelay
import Vapor

@main
enum Entrypoint {
    static func main() async {
        var env: Environment
        do {
            env = try Environment.detect()
        } catch {
            FileHandle.standardError.write(Data("rungic-push-relay: \(error)\n".utf8))
            exit(2)
        }
        // Vapor's own messages go to stderr; stdout carries only the per-request JSON lines.
        let level = Logger.Level(rawValue: Environment.get("LOG_LEVEL") ?? "info") ?? .info
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = level
            return handler
        }

        let command = env.arguments.dropFirst().first
        let needServer = command == nil || command == "serve" || command?.hasPrefix("-") == true

        let app: Application
        do {
            app = try await Application.make(env)
        } catch {
            FileHandle.standardError.write(Data("rungic-push-relay: \(error)\n".utf8))
            exit(2)
        }
        var status: Int32 = 0
        do {
            let config = try RelayConfig.fromEnvironment(needServer: needServer)
            try await configureProduction(app, config: config, needServer: needServer)
        } catch {
            FileHandle.standardError.write(Data("rungic-push-relay: \(error)\n".utf8))
            try? await app.asyncShutdown()
            exit(1)
        }
        do {
            try await app.execute()
        } catch {
            // Vapor has already reported command errors on stderr.
            status = 1
        }
        try? await app.asyncShutdown()
        exit(status)
    }
}
