import Foundation

/// Last-line heuristic, independent of tool instructions or the chosen mode.
/// Only the owner can continue in the target app, after the grant has ended.
enum ActionReview {
    static func requiresOwner(_ label: String) -> Bool {
        let folded = PilotElement.normalized(label).unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint
        }
        let text = String(folded)
        let compact = text.filter { $0.isLetter || $0.isNumber }
        if ["wallet", "applepay", "googlepay", "buynow", "paynow", "placeorder", "confirmorder",
            "transferfunds", "sendmoney", "movetotrash", "eraseall", "unsubscribe",
            "ウォレット", "支払い", "支払う", "決済", "送金", "振込", "購入", "注文を確定", "注文確定", "注文する",
            "今すぐ買う", "課金", "削除", "消去", "初期化", "ゴミ箱", "完全に消す", "退会",
            "パスワード", "暗証番号", "認証コード", "ワンタイムコード"].contains(where: compact.contains) {
            return true
        }
        let words = text.split { !$0.isLetter && !$0.isNumber }
        let sensitive: Set<Substring> = [
            "pay", "payment", "payments", "transfer", "buy", "checkout", "purchase", "subscribe",
            "delete", "erase", "remove", "trash", "destroy", "purge", "password", "passcode", "otp"
        ]
        return !sensitive.isDisjoint(with: words)
    }

    /// Keep a sequence of named taps to navigation. A form or confirmation
    /// should be reviewed as an individual step after seeing its context.
    static func singleStepOnly(_ label: String) -> Bool {
        let text = PilotElement.normalized(label)
        let english: Set<Substring> = [
            "accept", "agree", "allow", "authorize", "confirm", "install", "post", "publish",
            "save", "send", "share", "submit", "upload"
        ]
        return !english.isDisjoint(with: text.split { !$0.isLetter }) ||
            ["送信", "投稿", "公開", "同意", "許可", "インストール", "確定", "共有", "保存"].contains(where: text.contains)
    }

    static func wallet(_ app: String) -> Bool {
        let name = PilotElement.normalized(app)
        return name == "wallet" || name == "apple wallet" || name == "ウォレット" || name == "com.apple.passbook" ||
            name.hasPrefix("com.apple.passbook.") || name == "com.apple.wallet"
    }

    static func closeToSensitiveText(_ words: [PilotWord], from first: PilotPoint, to last: PilotPoint) -> Bool {
        words.contains {
            (min(first.x, last.x) - 135...max(first.x, last.x) + 135).contains($0.center.x) &&
            (min(first.y, last.y) - 38...max(first.y, last.y) + 38).contains($0.center.y) &&
            requiresOwner($0.label)
        }
    }
}

/// All time estimates are subordinate to the single owner-started deadline.
/// Reserve enough time for one input acknowledgement and a fresh observation.
struct PilotBudget {
    static let confirmationReserve = 3.5
    static let frameWindow = PilotGrant.freshness - 3
    static let pathSeconds = 36
    static let exchangeSeconds = 22
    static let graceCap = 26.0

    static func remaining(session: TimeInterval, graceSpent: TimeInterval?, estimate: TimeInterval) -> TimeInterval {
        guard let graceSpent else { return max(0, session) }
        return max(0, min(session, graceCap - max(0, graceSpent), estimate))
    }

    static func canBegin(_ remaining: TimeInterval) -> Bool {
        remaining.isFinite && remaining > confirmationReserve
    }

    /// Conservative whole seconds before either the frame or the input
    /// budget runs out. This is a hint, never permission for a gesture.
    static func inputWindow(remaining: TimeInterval, frameAge: TimeInterval) -> Int {
        guard canBegin(remaining), frameAge.isFinite, frameAge >= 0 else { return 0 }
        return Int(max(0, min(frameWindow - frameAge, remaining - confirmationReserve)))
    }
}
