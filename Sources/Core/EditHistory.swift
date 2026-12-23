import Foundation

/// Session-only history. Saving the recipe remains separate from this stack.
public struct EditHistory: Sendable {
    private var undoEntries: [EditRecipe] = []
    private var redoEntries: [EditRecipe] = []
    public init() {}
    public var canUndo: Bool { !undoEntries.isEmpty }
    public var canRedo: Bool { !redoEntries.isEmpty }
    public mutating func record(previous: EditRecipe) {
        undoEntries.append(previous)
        if undoEntries.count > 50 { undoEntries.removeFirst() }
        redoEntries.removeAll()
    }
    public mutating func undo(current: EditRecipe) -> EditRecipe? {
        guard let value = undoEntries.popLast() else { return nil }
        redoEntries.append(current); return value
    }
    public mutating func redo(current: EditRecipe) -> EditRecipe? {
        guard let value = redoEntries.popLast() else { return nil }
        undoEntries.append(current); return value
    }
    public mutating func clear() { undoEntries.removeAll(); redoEntries.removeAll() }
}
