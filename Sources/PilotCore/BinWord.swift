/// Pilot says Bin, as macOS does in British English (Sven, Q694); a search finds the same rows by "trash".
public enum BinWord {
    /// What a search reads for `text`: the text, with "trash" after it where it names the Bin.
    public static func searched(_ text: String) -> String {
        text.split(whereSeparator: { !$0.isLetter }).contains("Bin") ? text + " trash" : text
    }
}
