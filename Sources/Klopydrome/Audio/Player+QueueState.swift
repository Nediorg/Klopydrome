import Foundation
import NavidromeClient

extension Player {
    var currentSong: SubsonicSong? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var displaySong: SubsonicSong? {
        guard isCrossfading, let successorID = activeCrossfade?.successorID else {
            return currentSong
        }
        let nextIndex = currentIndex + 1
        if queue.indices.contains(nextIndex), queue[nextIndex].id == successorID {
            return queue[nextIndex]
        }
        return queue.first(where: { $0.id == successorID }) ?? currentSong
    }

    var hasQueue: Bool { !queue.isEmpty }

    func insert(_ songs: [SubsonicSong], at index: Int) {
        guard !songs.isEmpty else { return }
        let clampedIndex = min(max(index, 0), queue.count)
        queue.insert(contentsOf: songs, at: clampedIndex)
        if clampedIndex <= currentIndex {
            currentIndex += songs.count
        }
        syncPreloadedNextWithQueue()
    }

    func remove(at index: Int) {
        removeBatch(at: IndexSet(integer: index))
    }

    func removeBatch(at indices: IndexSet) {
        let valid = indices.filter { queue.indices.contains($0) }
        guard !valid.isEmpty else { return }
        if valid.count >= queue.count {
            setQueue([])
            return
        }
        let removingCurrent = valid.contains(currentIndex)
        let preferredSuccessorID: String? = removingCurrent
            ? queue.indices.dropFirst(currentIndex + 1).first(where: { !valid.contains($0) }).map { queue[$0].id }
            : nil
        let removedBeforeCurrent = valid.filter { $0 < currentIndex }.count

        for idx in valid.sorted(by: >) {
            queue.remove(at: idx)
        }

        if removingCurrent {
            if let preferredSuccessorID,
               let newIndex = queue.firstIndex(where: { $0.id == preferredSuccessorID }) {
                currentIndex = newIndex
            } else {
                currentIndex = min(max(0, currentIndex - removedBeforeCurrent), queue.count - 1)
            }
            startCurrent()
        } else {
            currentIndex = max(0, currentIndex - removedBeforeCurrent)
            syncPreloadedNextWithQueue()
        }
    }

    func reportFailure(_ message: String) {
        guard !hasReportedFailure else { return }
        hasReportedFailure = true
        lastError = message
        isPlaying = false
        isLoading = false
        isBuffering = false
        updateNowPlayingInfo()
    }

    func clearError() {
        lastError = nil
        hasReportedFailure = false
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard !queue.isEmpty else { return }
        let currentID = currentSong?.id
        var updated = queue
        updated.move(fromOffsets: offsets, toOffset: destination)
        queue = updated
        if let currentID, let newIndex = queue.firstIndex(where: { $0.id == currentID }) {
            currentIndex = newIndex
        }
        syncPreloadedNextWithQueue()
    }
}
