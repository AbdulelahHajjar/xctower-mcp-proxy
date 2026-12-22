/// Each update is scoped to one authenticated handoff connection.
package enum WorkspaceStatus: String {
    case prepared
    case opening
    case closing
    case open
    case unclaimed
    case keptPrevious
}
