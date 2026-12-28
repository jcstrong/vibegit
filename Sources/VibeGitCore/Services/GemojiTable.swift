import Foundation

/// Curated GitHub gemoji shortcode table for README rendering.
public enum GemojiTable {
    public static let map: [String: String] = [
        // Status & indicators
        "white_check_mark": "✅", "heavy_check_mark": "✔️", "ballot_box_with_check": "☑️",
        "x": "❌", "negative_squared_cross_mark": "❎", "warning": "⚠️", "no_entry": "⛔",
        "no_entry_sign": "🚫", "bangbang": "‼️", "interrobang": "⁉️", "question": "❓",
        "exclamation": "❗", "info": "ℹ️", "information_source": "ℹ️", "new": "🆕",
        "free": "🆓", "up": "🆙", "cool": "🆒", "ok": "🆗", "sos": "🆘",
        "red_circle": "🔴", "orange_circle": "🟠", "yellow_circle": "🟡", "green_circle": "🟢",
        "blue_circle": "🔵", "purple_circle": "🟣", "black_circle": "⚫", "white_circle": "⚪",
        "large_blue_diamond": "🔷", "large_orange_diamond": "🔶", "small_blue_diamond": "🔹",
        "small_orange_diamond": "🔸", "construction": "🚧", "rotating_light": "🚨",
        // Engineering & GitHub README favorites
        "rocket": "🚀", "sparkles": "✨", "fire": "🔥", "zap": "⚡", "boom": "💥",
        "star": "⭐", "star2": "🌟", "dizzy": "💫", "tada": "🎉", "confetti_ball": "🎊",
        "bulb": "💡", "memo": "📝", "book": "📖", "books": "📚", "bookmark": "🔖",
        "bookmark_tabs": "📑", "page_facing_up": "📄", "page_with_curl": "📃", "scroll": "📜",
        "clipboard": "📋", "pushpin": "📌", "round_pushpin": "📍", "paperclip": "📎",
        "link": "🔗", "mag": "🔍", "mag_right": "🔎", "lock": "🔒", "unlock": "🔓",
        "key": "🔑", "shield": "🛡️", "wrench": "🔧", "hammer": "🔨", "hammer_and_wrench": "🛠️",
        "gear": "⚙️", "nut_and_bolt": "🔩", "package": "📦", "inbox_tray": "📥",
        "outbox_tray": "📤", "mailbox": "📫", "email": "📧", "envelope": "✉️",
        "computer": "💻", "desktop_computer": "🖥️", "keyboard": "⌨️", "globe_with_meridians": "🌐",
        "earth_americas": "🌎", "earth_asia": "🌏", "earth_africa": "🌍", "cloud": "☁️",
        "bug": "🐛", "beetle": "🪲", "ant": "🐜", "lady_beetle": "🐞", "microscope": "🔬",
        "telescope": "🔭", "test_tube": "🧪", "alembic": "⚗️", "dna": "🧬",
        "chart_with_upwards_trend": "📈", "chart_with_downwards_trend": "📉", "bar_chart": "📊",
        "stopwatch": "⏱️", "timer_clock": "⏲️", "hourglass": "⌛", "hourglass_flowing_sand": "⏳",
        "clock": "🕐", "alarm_clock": "⏰", "calendar": "📅", "date": "📅",
        "art": "🎨", "lipstick": "💄", "camera": "📷", "video_camera": "📹", "tv": "📺",
        "movie_camera": "🎥", "headphones": "🎧", "musical_note": "🎵", "notes": "🎶",
        "speaker": "🔈", "loudspeaker": "📢", "mega": "📣", "bell": "🔔", "no_bell": "🔕",
        "speech_balloon": "💬", "thought_balloon": "💭", "bulb_idea": "💡",
        "building_construction": "🏗️", "bricks": "🧱", "toolbox": "🧰", "magnet": "🧲",
        "broom": "🧹", "wastebasket": "🗑️", "recycle": "♻️", "label": "🏷️",
        "compass": "🧭", "map": "🗺️", "world_map": "🗺️", "triangular_flag_on_post": "🚩",
        "checkered_flag": "🏁", "crossed_flags": "🎌", "trophy": "🏆", "medal_sports": "🏅",
        "1st_place_medal": "🥇", "2nd_place_medal": "🥈", "3rd_place_medal": "🥉",
        "gem": "💎", "crown": "👑", "gift": "🎁", "ribbon": "🎀", "balloon": "🎈",
        "coffee": "☕", "tea": "🍵", "beer": "🍺", "beers": "🍻", "pizza": "🍕",
        "apple": "🍎", "green_apple": "🍏", "tangerine": "🍊", "lemon": "🍋",
        // Hands & gestures
        "+1": "👍", "thumbsup": "👍", "-1": "👎", "thumbsdown": "👎",
        "clap": "👏", "raised_hands": "🙌", "pray": "🙏", "handshake": "🤝",
        "muscle": "💪", "wave": "👋", "ok_hand": "👌", "v": "✌️", "metal": "🤘",
        "point_right": "👉", "point_left": "👈", "point_up": "☝️", "point_down": "👇",
        "eyes": "👀", "eye": "👁️", "brain": "🧠", "heart": "❤️", "orange_heart": "🧡",
        "yellow_heart": "💛", "green_heart": "💚", "blue_heart": "💙", "purple_heart": "💜",
        "black_heart": "🖤", "white_heart": "🤍", "broken_heart": "💔", "sparkling_heart": "💖",
        "100": "💯",
        // Faces & people
        "smile": "😄", "smiley": "😃", "grinning": "😀", "blush": "😊", "wink": "😉",
        "heart_eyes": "😍", "sunglasses": "😎", "thinking": "🤔", "neutral_face": "😐",
        "sweat_smile": "😅", "joy": "😂", "rofl": "🤣", "cry": "😢", "sob": "😭",
        "scream": "😱", "rage": "😡", "exploding_head": "🤯", "partying_face": "🥳",
        "nerd_face": "🤓", "robot": "🤖", "ghost": "👻", "alien": "👽", "skull": "💀",
        "technologist": "🧑‍💻", "woman_technologist": "👩‍💻", "man_technologist": "👨‍💻",
        "busts_in_silhouette": "👥", "bust_in_silhouette": "👤",
        // Arrows & symbols
        "arrow_right": "➡️", "arrow_left": "⬅️", "arrow_up": "⬆️", "arrow_down": "⬇️",
        "arrow_upper_right": "↗️", "arrow_lower_right": "↘️", "arrow_lower_left": "↙️",
        "arrow_upper_left": "↖️", "arrows_counterclockwise": "🔄", "repeat": "🔁",
        "fast_forward": "⏩", "rewind": "⏪", "play_or_pause_button": "⏯️",
        "heavy_plus_sign": "➕", "heavy_minus_sign": "➖", "heavy_division_sign": "➗",
        "copyright": "©️", "registered": "®️", "tm": "™️", "infinity": "♾️",
        // Animals & nature
        "octopus": "🐙", "whale": "🐳", "dolphin": "🐬", "unicorn": "🦄", "cat": "🐱",
        "dog": "🐶", "fox_face": "🦊", "owl": "🦉", "eagle": "🦅", "bee": "🐝",
        "butterfly": "🦋", "crab": "🦀", "snake": "🐍", "turtle": "🐢", "dragon": "🐉",
        "seedling": "🌱", "evergreen_tree": "🌲", "deciduous_tree": "🌳", "herb": "🌿",
        "four_leaf_clover": "🍀", "cherry_blossom": "🌸", "sunflower": "🌻",
        "sunny": "☀️", "rainbow": "🌈", "snowflake": "❄️", "droplet": "💧", "ocean": "🌊",
        // Numbers
        "zero": "0️⃣", "one": "1️⃣", "two": "2️⃣", "three": "3️⃣", "four": "4️⃣",
        "five": "5️⃣", "six": "6️⃣", "seven": "7️⃣", "eight": "8️⃣", "nine": "9️⃣",
        "keycap_ten": "🔟", "hash": "#️⃣", "asterisk": "*️⃣"
    ]

    /// Replaces `:shortcode:` tokens inside plain text while preserving unmatched colons verbatim.
    public static func replaceShortcodes(in text: String) -> String {
        guard text.contains(":") else { return text }
        var result = String()
        result.reserveCapacity(text.count)

        var idx = text.startIndex
        let end = text.endIndex

        while idx < end {
            if text[idx] == ":" {
                let nameStart = text.index(after: idx)
                var scan = nameStart
                var valid = true
                while scan < end && text[scan] != ":" {
                    let ch = text[scan]
                    if !(ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "+" || ch == "-")) {
                        valid = false
                        break
                    }
                    scan = text.index(after: scan)
                }
                if valid, scan > nameStart, scan < end, text[scan] == ":" {
                    let key = String(text[nameStart..<scan])
                    if let emoji = map[key] {
                        result.append(emoji)
                        idx = text.index(after: scan)
                        continue
                    }
                }
            }
            result.append(text[idx])
            idx = text.index(after: idx)
        }
        return result
    }
}
