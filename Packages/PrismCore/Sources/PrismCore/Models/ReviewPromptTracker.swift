import Foundation

/// Policy constants for App Store review prompting after successful real play sessions.
public enum ReviewPromptPolicy: Sendable {
    public static let minimumPlaybackSeconds: TimeInterval = 30
    public static let successfulSessionCountKey = "prismplay.review.successfulSessionCount.v1"
    public static let hasPromptedKey = "prismplay.review.hasPrompted.v1"
}

/// Tracks live real-stream playback and determines when to request an App Store review.
@MainActor
public final class ReviewPromptTracker {
    private let defaults: UserDefaults
    private let minimumPlaybackSeconds: TimeInterval
    private var isTrackingRealSession = false
    private var firstLiveFrameAt: Date?

    public init(
        defaults: UserDefaults = .standard,
        minimumPlaybackSeconds: TimeInterval = ReviewPromptPolicy.minimumPlaybackSeconds
    ) {
        self.defaults = defaults
        self.minimumPlaybackSeconds = max(0, minimumPlaybackSeconds)
    }

    public var successfulSessionCount: Int {
        defaults.integer(forKey: ReviewPromptPolicy.successfulSessionCountKey)
    }

    public var hasPrompted: Bool {
        defaults.bool(forKey: ReviewPromptPolicy.hasPromptedKey)
    }

    /// Starts tracking a new stream or resets tracking for a local Video Lab self-test.
    public func beginSession(isSelfTest: Bool) {
        firstLiveFrameAt = nil
        isTrackingRealSession = !isSelfTest
    }

    /// Captures the timestamp of the first decoded, non-zero video frame in the active session.
    public func recordLiveFrameIfNeeded(metrics: StreamMetrics, hasError: Bool, now: Date = Date()) {
        guard isTrackingRealSession,
              !hasError,
              firstLiveFrameAt == nil,
              metrics.fps > 0,
              metrics.width > 0,
              metrics.height > 0
        else { return }
        firstLiveFrameAt = now
    }

    /// Completes session tracking and returns `true` when the app should trigger a review prompt.
    public func endSession(hadError: Bool, now: Date = Date()) -> Bool {
        let wasTracking = isTrackingRealSession
        let firstFrame = firstLiveFrameAt
        isTrackingRealSession = false
        firstLiveFrameAt = nil

        guard wasTracking, !hadError, let firstFrame else {
            return false
        }

        let elapsed = now.timeIntervalSince(firstFrame)
        guard elapsed >= minimumPlaybackSeconds else {
            return false
        }

        let nextCount = successfulSessionCount + 1
        defaults.set(nextCount, forKey: ReviewPromptPolicy.successfulSessionCountKey)

        return !hasPrompted && nextCount >= 1
    }

    /// Records that the StoreKit review prompt was triggered so future sessions won't re-prompt.
    public func markPrompted() {
        defaults.set(true, forKey: ReviewPromptPolicy.hasPromptedKey)
    }
}
