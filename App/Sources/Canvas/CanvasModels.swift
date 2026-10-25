import Foundation

// Canvas LMS response shapes. Every field is optional because Canvas leaves out whatever a school or a course has
// switched off (grades hidden, no due date, no term), and a missing field must never make a whole list fail to decode.
// Keys arrive in snake_case and are converted by the decoder in `CanvasCoding`.

enum CanvasCoding {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = CanvasDates.parse(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
}

enum CanvasDates {
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static func parse(_ text: String) -> Date? { plain.date(from: text) ?? fractional.date(from: text) }
}

/// Canvas ids are integers in the REST API but can arrive as strings elsewhere; both decode to an Int.
struct CanvasID: Codable, Hashable, Sendable, ExpressibleByIntegerLiteral {
    let value: Int
    init(_ value: Int) { self.value = value }
    init(integerLiteral value: Int) { self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i }
        else if let s = try? c.decode(String.self), let i = Int(s) { value = i }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an id") }
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(value) }
}

struct CanvasTerm: Codable, Hashable, Sendable {
    var id: CanvasID?
    var name: String?
    var startAt: Date?
    var endAt: Date?
}

struct CanvasEnrollment: Codable, Hashable, Sendable {
    var type: String?
    var role: String?
    var enrollmentState: String?
    var computedCurrentScore: Double?
    var computedFinalScore: Double?
    var computedCurrentGrade: String?
    var computedFinalGrade: String?
    var courseId: CanvasID?
    var grades: CanvasGrades?
}

struct CanvasGrades: Codable, Hashable, Sendable {
    var currentScore: Double?
    var finalScore: Double?
    var currentGrade: String?
    var finalGrade: String?
    var htmlUrl: String?
}

struct CanvasPerson: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID?
    var name: String?
    var displayName: String?
    var shortName: String?
    var sortableName: String?
    var avatarImageUrl: String?
    var email: String?
    var loginId: String?
    var enrollments: [CanvasEnrollment]?
    var label: String { displayName ?? name ?? shortName ?? "Someone" }
}

struct CanvasCourse: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var name: String?
    var courseCode: String?
    var originalName: String?
    var workflowState: String?
    var term: CanvasTerm?
    var enrollments: [CanvasEnrollment]?
    var syllabusBody: String?
    var teachers: [CanvasPerson]?
    var startAt: Date?
    var endAt: Date?
    var defaultView: String?
    var htmlUrl: String?
    var isFavorite: Bool?
    var hideFinalGrades: Bool?
    var applyAssignmentGroupWeights: Bool?
    var accessRestrictedByDate: Bool?

    var title: String { (name ?? courseCode ?? "Course \(id.value)") }
    var code: String { courseCode ?? name ?? "" }
    var studentEnrollment: CanvasEnrollment? { enrollments?.first(where: { ($0.type ?? "").lowercased().contains("student") }) ?? enrollments?.first }
    var currentScore: Double? { studentEnrollment?.computedCurrentScore ?? studentEnrollment?.grades?.currentScore }
    var currentGrade: String? { studentEnrollment?.computedCurrentGrade ?? studentEnrollment?.grades?.currentGrade }
}

struct CanvasSubmission: Codable, Hashable, Sendable {
    var id: CanvasID?
    var assignmentId: CanvasID?
    var score: Double?
    var grade: String?
    var workflowState: String?
    var submittedAt: Date?
    var gradedAt: Date?
    var late: Bool?
    var missing: Bool?
    var excused: Bool?
    var secondsLate: Int?
    var attempt: Int?
    var submissionType: String?
    var body: String?
    var url: String?
    var previewUrl: String?
    var pointsDeducted: Double?
    var enteredScore: Double?
    var submissionComments: [CanvasComment]?
    var rubricAssessment: [String: CanvasRubricAssessmentEntry]?
    var htmlUrl: String?

    var isSubmitted: Bool {
        switch workflowState ?? "" {
        case "submitted", "graded", "pending_review": return true
        default: return submittedAt != nil
        }
    }
    var isGraded: Bool { score != nil && (workflowState ?? "graded") == "graded" }
}

struct CanvasComment: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID?
    var authorName: String?
    var comment: String?
    var createdAt: Date?
    var author: CanvasPerson?
    var stableID: String { "\(id?.value ?? 0)-\(createdAt?.timeIntervalSince1970 ?? 0)" }
}

struct CanvasRubricAssessmentEntry: Codable, Hashable, Sendable {
    var points: Double?
    var comments: String?
    var ratingId: String?
}

struct CanvasRubricRating: Codable, Hashable, Sendable, Identifiable {
    var id: String?
    var description: String?
    var longDescription: String?
    var points: Double?
}

struct CanvasRubricCriterion: Codable, Hashable, Sendable, Identifiable {
    var id: String?
    var description: String?
    var longDescription: String?
    var points: Double?
    var ratings: [CanvasRubricRating]?
}

struct CanvasAssignment: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var courseId: CanvasID?
    var name: String?
    var description: String?
    var dueAt: Date?
    var lockAt: Date?
    var unlockAt: Date?
    var pointsPossible: Double?
    var gradingType: String?
    var submissionTypes: [String]?
    var htmlUrl: String?
    var assignmentGroupId: CanvasID?
    var published: Bool?
    var lockedForUser: Bool?
    var hasSubmittedSubmissions: Bool?
    var omitFromFinalGrade: Bool?
    var submission: CanvasSubmission?
    var rubric: [CanvasRubricCriterion]?
    var allowedExtensions: [String]?
    var isQuizAssignment: Bool?
    var quizId: CanvasID?
    var discussionTopic: CanvasTopicRef?
    var allowedAttempts: Int?

    var title: String { name ?? "Assignment" }
    var types: [String] { submissionTypes ?? [] }
    var needsSubmission: Bool { !types.isEmpty && !types.allSatisfy { $0 == "none" || $0 == "not_graded" || $0 == "on_paper" } }
    var isSubmitted: Bool { submission?.isSubmitted == true }
    var isExcused: Bool { submission?.excused == true }
    /// Work that still has to be handed in.
    var isOutstanding: Bool { needsSubmission && !isSubmitted && !isExcused && published != false }
    var isMissing: Bool { submission?.missing == true || (isOutstanding && (dueAt ?? .distantFuture) < Date()) }
}

struct CanvasTopicRef: Codable, Hashable, Sendable { var id: CanvasID? }

struct CanvasAssignmentGroup: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var name: String?
    var groupWeight: Double?
    var position: Int?
    var assignments: [CanvasAssignment]?
    var rules: CanvasGroupRules?
}

struct CanvasGroupRules: Codable, Hashable, Sendable {
    var dropLowest: Int?
    var dropHighest: Int?
    var neverDrop: [CanvasID]?
}

struct CanvasModuleItem: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var title: String?
    var type: String?
    var htmlUrl: String?
    var url: String?
    var indent: Int?
    var contentId: CanvasID?
    var pageUrl: String?
    var externalUrl: String?
    var completionRequirement: CanvasCompletion?
    var contentDetails: CanvasContentDetails?
}
struct CanvasCompletion: Codable, Hashable, Sendable { var type: String?; var completed: Bool? }
struct CanvasContentDetails: Codable, Hashable, Sendable { var dueAt: Date?; var pointsPossible: Double? }

struct CanvasModule: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var name: String?
    var position: Int?
    var state: String?
    var unlockAt: Date?
    var itemsCount: Int?
    var items: [CanvasModuleItem]?
}

struct CanvasTopic: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var title: String?
    var message: String?
    var postedAt: Date?
    var lastReplyAt: Date?
    var delayedPostAt: Date?
    var htmlUrl: String?
    var author: CanvasPerson?
    var userName: String?
    var readState: String?
    var unreadCount: Int?
    var discussionSubentryCount: Int?
    var pinned: Bool?
    var locked: Bool?
    var contextCode: String?
    var courseId: CanvasID?
    var assignment: CanvasAssignment?

    var isUnread: Bool { readState == "unread" }
    /// Announcements name the course in `context_code` ("course_123").
    var courseID: Int? { courseId?.value ?? contextCode.flatMap { $0.hasPrefix("course_") ? Int($0.dropFirst(7)) : nil } }
    var authorName: String { author?.label ?? userName ?? "" }
}

struct CanvasPage: Codable, Hashable, Sendable, Identifiable {
    var pageId: CanvasID?
    var url: String?
    var title: String?
    var body: String?
    var updatedAt: Date?
    var createdAt: Date?
    var frontPage: Bool?
    var htmlUrl: String?
    var published: Bool?
    var id: String { url ?? "\(pageId?.value ?? 0)" }
}

struct CanvasFile: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var folderId: CanvasID?
    var displayName: String?
    var filename: String?
    var contentType: String?
    var url: String?
    var size: Int64?
    var createdAt: Date?
    var updatedAt: Date?
    var modifiedAt: Date?
    var locked: Bool?
    var hidden: Bool?
    var lockedForUser: Bool?
    var mimeClass: String?
    var name: String { displayName ?? filename ?? "File" }
}

struct CanvasFolder: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var name: String?
    var fullName: String?
    var parentFolderId: CanvasID?
    var filesCount: Int?
    var foldersCount: Int?
}

struct CanvasQuiz: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var title: String?
    var dueAt: Date?
    var lockAt: Date?
    var unlockAt: Date?
    var pointsPossible: Double?
    var questionCount: Int?
    var timeLimit: Int?
    var allowedAttempts: Int?
    var quizType: String?
    var htmlUrl: String?
    var published: Bool?
    var lockedForUser: Bool?
    var assignmentId: CanvasID?
}

struct CanvasTab: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var label: String?
    var hidden: Bool?
    var htmlUrl: String?
    var type: String?
}

struct CanvasGroup: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var name: String?
    var description: String?
    var membersCount: Int?
    var courseId: CanvasID?
    var users: [CanvasPerson]?
}

struct CanvasConversation: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var subject: String?
    var workflowState: String?
    var lastMessage: String?
    var lastMessageAt: Date?
    var messageCount: Int?
    var starred: Bool?
    var participants: [CanvasPerson]?
    var audience: [CanvasID]?
    var contextName: String?
    var contextCode: String?
    var messages: [CanvasMessage]?
    var isUnread: Bool { workflowState == "unread" }
}

struct CanvasMessage: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var body: String?
    var createdAt: Date?
    var authorId: CanvasID?
}

struct CanvasCalendarEvent: Codable, Hashable, Sendable, Identifiable {
    var id: CanvasID
    var title: String?
    var startAt: Date?
    var endAt: Date?
    var description: String?
    var locationName: String?
    var htmlUrl: String?
    var contextCode: String?
    var contextName: String?
    var allDay: Bool?
    var type: String?
    var assignment: CanvasAssignment?
    var courseID: Int? { contextCode.flatMap { $0.hasPrefix("course_") ? Int($0.dropFirst(7)) : nil } }
}

struct CanvasPlannable: Codable, Hashable, Sendable {
    var id: CanvasID?
    var title: String?
    var dueAt: Date?
    var todoDate: Date?
    var pointsPossible: Double?
}

struct CanvasPlannerOverride: Codable, Hashable, Sendable {
    var id: CanvasID?
    var markedComplete: Bool?
    var dismissed: Bool?
}

struct CanvasPlannerSubmissions: Codable, Hashable, Sendable {
    var submitted: Bool?
    var excused: Bool?
    var graded: Bool?
    var late: Bool?
    var missing: Bool?
    var needsGrading: Bool?
    var hasFeedback: Bool?

    init() {}

    /// Canvas sends `false` instead of an object for items that can't be submitted to.
    init(from decoder: Decoder) throws {
        if let flag = try? decoder.singleValueContainer().decode(Bool.self) { submitted = flag; return }
        struct Inner: Decodable {
            var submitted: Bool?; var excused: Bool?; var graded: Bool?; var late: Bool?
            var missing: Bool?; var needsGrading: Bool?; var hasFeedback: Bool?
        }
        let inner = try Inner(from: decoder)
        submitted = inner.submitted; excused = inner.excused; graded = inner.graded; late = inner.late
        missing = inner.missing; needsGrading = inner.needsGrading; hasFeedback = inner.hasFeedback
    }
}

struct CanvasPlannerItem: Codable, Hashable, Sendable, Identifiable {
    var plannableId: CanvasID?
    var plannableType: String?
    var plannableDate: Date?
    var courseId: CanvasID?
    var contextType: String?
    var contextName: String?
    var htmlUrl: String?
    var plannable: CanvasPlannable?
    var plannerOverride: CanvasPlannerOverride?
    var submissions: CanvasPlannerSubmissions?
    var newActivity: Bool?
    var id: String { "\(plannableType ?? "x")-\(plannableId?.value ?? plannable?.id?.value ?? 0)" }
    var title: String { plannable?.title ?? "Item" }
    var isComplete: Bool { plannerOverride?.markedComplete == true || submissions?.submitted == true }
}

struct CanvasProfile: Codable, Hashable, Sendable {
    var id: CanvasID?
    var name: String?
    var shortName: String?
    var primaryEmail: String?
    var loginId: String?
    var avatarUrl: String?
    var timeZone: String?
}

struct CanvasUnreadCount: Codable, Hashable, Sendable { var unreadCount: String? }
