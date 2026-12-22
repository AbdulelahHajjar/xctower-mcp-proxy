import AppKit
import Testing
@testable import XCTower

struct XcodeEventsTests {
    typealias Descriptor = NSAppleEventDescriptor

    @Test func selectsWorkspaceWindowsAndResolvesEachByID() throws {
        let first = "/Projects/One/Sample.xcodeproj"
        let second = "/Projects/Two/Sample.xcodeproj"
        let windows = try XcodeEvents().workspaceWindows(pid: 42) { request in
            let property = try field(request, keyAEKeyData).typeCodeValue
            let source = try field(request, keyAEContainer)
            if property == pID {
                let comparison = try field(source, keyAEKeyData)
                let lhs = try field(comparison, keyAEObject1)
                #expect(try field(lhs, keyAEKeyData).typeCodeValue == pClass)
                #expect(try field(field(lhs, keyAEContainer), keyAEKeyData).typeCodeValue == cDocument)
                #expect(try field(comparison, keyAEObject2).typeCodeValue == NSHFSTypeCodeFromFileType("'wksd'"))
                return list(Descriptor(int32: 8), Descriptor(int32: 9), Descriptor(int32: 7))
            }

            #expect(property == NSHFSTypeCodeFromFileType("'ppth'"))
            #expect(try field(source, keyAEKeyData).typeCodeValue == cDocument)
            let comparison = try field(field(source, keyAEContainer), keyAEKeyData)
            #expect(try field(field(comparison, keyAEObject1), keyAEKeyData).typeCodeValue == pID)
            switch try field(comparison, keyAEObject2).int32Value {
            case 7: return list(Descriptor(string: first))
            case 8: return list(Descriptor(string: second))
            case 9: return list() // Closed between the ID and path reads.
            default: throw Failure("Unexpected window lookup")
            }
        }

        #expect(windows == [
            ProjectWindow(pid: 42, id: 8, path: second),
            ProjectWindow(pid: 42, id: 7, path: first)
        ])
    }

    @Test func rejectsIncompleteOrAmbiguousWorkspaceListings() {
        let path = Descriptor(string: "/Sample.xcodeproj")
        let missing = Descriptor(typeCode: NSHFSTypeCodeFromFileType("'msng'"))
        for invalid in [path, list(missing), list(path, path), list(Descriptor(string: "relative"))] {
            #expect(throws: Failure.self) {
                try XcodeEvents().workspaceWindows(pid: 42) { request in
                    try field(request, keyAEKeyData).typeCodeValue == pID ? list(Descriptor(int32: 7)) : invalid
                }
            }
        }
    }
}

// MARK: - Private

private extension XcodeEventsTests {
    func field(_ descriptor: Descriptor, _ key: Int) throws -> Descriptor {
        try #require(descriptor.coerce(toDescriptorType: typeAERecord)?.forKeyword(AEKeyword(key)))
    }

    func list(_ values: Descriptor...) -> Descriptor {
        let list = Descriptor.list()
        for (offset, value) in values.enumerated() {
            list.insert(value, at: offset + 1)
        }
        return list
    }
}
