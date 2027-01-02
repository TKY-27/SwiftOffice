import Foundation
import SwiftOfficeCore
import SwiftPPTX

// MARK: - [MS-PPT] §2.3 Persist Object Directory

/// The live persist-ID -> stream-offset table of a `PowerPoint Document` stream.
///
/// Built from `CurrentUserAtom.offsetToCurrentEdit` and the `UserEditAtom.offsetLastEdit` chain. Each
/// edit's `PersistDirectoryAtom` (0x1772) is applied newest first, so an object rewritten by an
/// incremental save resolves to its latest revision and superseded containers are never visited.
struct PPTPersistDirectory {
    private(set) var offsets: [UInt32: Int] = [:]
    private(set) var documentPersistID: UInt32 = 0

    private static let maxEditChainLength = 4_096

    /// Returns `nil` when the chain is absent or malformed so callers fall back to a full stream scan.
    init?(stream: Data, currentUser: Data) throws(OfficeError) {
        // CurrentUserAtom: 8-byte header, then size, headerToken, offsetToCurrentEdit (body offset 8).
        guard currentUser.count >= 20,
              (try? BinaryCursor.uint16LE(currentUser, at: 2)) == 0x0FF6,
              let firstEdit = try? BinaryCursor.uint32LE(currentUser, at: 16) else {
            return nil
        }
        guard var editOffset = Int(exactly: firstEdit) else { return nil }
        var visited: Set<Int> = []
        var sawDocumentRef = false
        repeat {
            guard visited.insert(editOffset).inserted, visited.count <= Self.maxEditChainLength,
                  let edit = Self.record(at: editOffset, in: stream), edit.recType == 0x0FF5,
                  edit.body.count >= 28 else {
                return nil
            }
            var reader = BinaryCursor(edit.body)
            try reader.skip(8)
            let offsetLastEdit = try reader.readUInt32LE()
            let offsetPersistDirectory = try reader.readUInt32LE()
            let docPersistIdRef = try reader.readUInt32LE()
            if edit.body.count >= 32 {
                try reader.skip(8)
                if (try reader.readUInt32LE()) != 0 {
                    throw .unsupportedEncryption("Legacy PowerPoint UserEditAtom indicates encryption")
                }
            }
            if !sawDocumentRef {
                documentPersistID = docPersistIdRef
                sawDocumentRef = true
            }
            guard let next = Int(exactly: offsetLastEdit), let offset = Int(exactly: offsetPersistDirectory),
                  mergeDirectory(at: offset, in: stream) else { return nil }
            editOffset = next
        } while editOffset != 0
    }

    /// Older edits never overwrite an entry already supplied by a newer one.
    private mutating func mergeDirectory(at offset: Int, in stream: Data) -> Bool {
        guard let atom = Self.record(at: offset, in: stream), atom.recType == 0x1772 else { return false }
        var reader = BinaryCursor(atom.body)
        while reader.remaining >= 4 {
            guard let word = try? reader.readUInt32LE() else { return false }
            let startID = word & 0x000F_FFFF
            let count = Int(word >> 20)
            guard count * 4 <= reader.remaining else { return false }
            for idx in 0 ..< count {
                guard let entryOffset = try? reader.readUInt32LE() else { return false }
                let persistID = startID + UInt32(idx)
                if offsets[persistID] == nil { offsets[persistID] = Int(exactly: entryOffset) }
            }
        }
        return true
    }

    /// The record a persist ID points at, only if it has the expected record type.
    func record(persistID: UInt32, in stream: Data, expecting recType: UInt16) -> PPTBinaryImporter.RecordHeader? {
        guard let offset = offsets[persistID],
              let found = Self.record(at: offset, in: stream),
              found.recType == recType else {
            return nil
        }
        return found
    }

    private static func record(at offset: Int, in stream: Data) -> PPTBinaryImporter.RecordHeader? {
        guard offset >= 0, offset < stream.count else { return nil }
        let slice = stream[(stream.startIndex + offset)...]
        var pos = slice.startIndex
        return PPTBinaryImporter.readRecordHeader(in: slice, pos: &pos)
    }
}

extension PPTBinaryImporter {
    /// Assembles slides from the active `DocumentContainer`: master `SlideListWithText` (instance 0) gives
    /// presentation order and placeholder text; each `SlidePersistAtom.persistIdRef` selects its
    /// `SlideContainer`, whose `SlideAtom.notesIdRef` selects the `NotesContainer` through the notes list.
    func assembleFromPersistDirectory(stream: Data, pictures: PPTPictures) throws(OfficeError) -> [Slide]? {
        guard let currentUser = currentUserStream,
              let directory = try PPTPersistDirectory(stream: stream, currentUser: currentUser),
              let document = directory.record(
                  persistID: directory.documentPersistID,
                  in: stream,
                  expecting: 0x03E8
              ) else {
            return nil
        }
        var lists = StreamCollector()
        var notesPersistByNotesID: [UInt32: UInt32] = [:]
        var pos = document.body.startIndex
        while let child = Self.readRecordHeader(in: document.body, pos: &pos) {
            if child.recType == 0x07E4, child.body.count > 12 { pictures.report.dropped("Sounds") }
            if child.recType == 0x03E9 { pictures.size = PPTPictures.slideSize(child.body) }
            if child.recType == 0x040B { try pictures.readStore(child.body) }
            if child.recType == 0x0FD9 { readDocumentHeaders(child, into: &lists) }
            guard child.recType == 0x0FF0 else { continue }
            let instance = child.verAndInst >> 4
            parseSlideList(instance: instance, payload: child.body, collector: &lists)
            if instance == 2 {
                for (persistID, notesID) in Self.slidePersistAtoms(in: child.body) where notesID != 0 {
                    notesPersistByNotesID[notesID] = persistID
                }
            }
        }

        guard lists.listSlides.count <= limits.maxSlideCount else { throw .limitExceeded("Too many slides") }
        var slides: [Slide] = []
        for entry in lists.listSlides {
            let container: SlideAccumulator?
            if let record = directory.record(persistID: entry.persistID, in: stream, expecting: 0x03EE) {
                container = try parseSlideContainer(payload: record.body)
            } else {
                container = nil
            }
            let notesID = container?.notesID ?? 0
            var drawingNotes: [TextBlock] = []
            if notesID != 0, let notesPersist = notesPersistByNotesID[notesID],
               let notesRecord = directory.record(persistID: notesPersist, in: stream, expecting: 0x03F0) {
                var notesCollector = StreamCollector()
                try parseNotesContainer(payload: notesRecord.body, collector: &notesCollector)
                drawingNotes = notesCollector.containerNotesBySlideID.values.flatMap { $0 }
            }
            let notes = mergedBlocks(listTexts: lists.listNotesByID[notesID] ?? [], drawingTexts: drawingNotes).map(\.text)
            let blocks = mergedBlocks(listTexts: entry.texts, drawingTexts: container?.texts ?? [])
            var slide = buildSlide(blocks: blocks, rawNotes: notes + lists.notesHeaders, headers: container?.headers ?? lists.slideHeaders)
            slide.isHidden = container?.isHidden ?? false
            try pictures.add(container, to: &slide, index: slides.count)
            slides.append(slide)
        }
        return slides
    }

    /// `(persistIdRef, slideId/notesId)` of each `SlidePersistAtom` (0x03F3) in a `SlideListWithText`.
    private static func slidePersistAtoms(in payload: Data.SubSequence) -> [(UInt32, UInt32)] {
        var atoms: [(UInt32, UInt32)] = []
        var pos = payload.startIndex
        while let header = readRecordHeader(in: payload, pos: &pos) {
            guard header.recType == 0x03F3, header.body.count >= 16 else { continue }
            var reader = BinaryCursor(header.body)
            guard let persistID = try? reader.readUInt32LE(), (try? reader.skip(8)) != nil,
                  let itemID = try? reader.readUInt32LE() else { continue }
            atoms.append((persistID, itemID))
        }
        return atoms
    }
}
