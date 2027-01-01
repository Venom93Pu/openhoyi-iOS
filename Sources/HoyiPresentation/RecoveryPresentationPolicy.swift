import Foundation
import HoyiProtocol
import HoyiSession

/// Pure visibility policy for the Home recovery banner and its acknowledge/dismiss button (`#367` / `#371`).
/// Keeps `setting`, `cupReset`, `sleepSchedule`, and `sleepNow` completely quiet while preserving
/// `shot`, `split`, unconsumed `brewWait`, and corrupt `unknown` alerts.
public enum HomeRecoveryNoticePolicy: Sendable {
    public static func shouldShowAcknowledgeButton(
        splitRecovery: Bool,
        hasManualSafetyMessage: Bool,
        machineWriteRecoveryKind: MachineWriteRecoveryState.Kind?,
        brewPreparationState: BrewPreparation.State,
        brewWaitConsumedByActiveShot: Bool,
        machineWriteAcknowledgementAvailable: Bool,
        localWriteProgress: Bool,
        canDismissWrite: Bool = false
    ) -> Bool {
        if splitRecovery || hasManualSafetyMessage {
            return true
        }
        if localWriteProgress || (!machineWriteAcknowledgementAvailable && !canDismissWrite) {
            return false
        }
        if MachineRecoveryWarningPolicy.warningKind(
            kind: machineWriteRecoveryKind,
            preparation: brewPreparationState,
            consumedByActiveShot: brewWaitConsumedByActiveShot
        ) != nil {
            return true
        }
        return machineWriteRecoveryKind == nil
            && brewPreparationState == .unknown
            && canDismissWrite
    }
}

/// Pure geometry policy for top banners on `HomeView` so they never collide with the floating
/// top-right frameless "Today's Bean Menu" button (`96pt` width + `16pt` trailing margin + `12pt` gap = `124pt`).
public enum HomeTopBannerLayout: Sendable {
    public static let todayMenuWidthPt: Double = 96
    public static let todayMenuEndMarginPt: Double = 16
    public static let todayMenuBreathingGapPt: Double = 12
    public static let topOverlayReservedEndPt: Double =
        todayMenuWidthPt + todayMenuEndMarginPt + todayMenuBreathingGapPt

    /// Extra trailing margin (in pt) inside `HomeView`'s content column so top banners stay
    /// comfortably clear of the floating Today's Bean Menu button in wide tablet landscape.
    /// Phone portrait and compact landscape dock the button inline, so `0pt` extra margin is needed.
    public static func topOverlayEndMarginPt(
        isPhonePortrait: Bool,
        isCompactLandscape: Bool,
        pageSidePt: Double
    ) -> Double {
        if isPhonePortrait || isCompactLandscape {
            return 0
        }
        return max(0, topOverlayReservedEndPt - pageSidePt)
    }
}

/// Pure presentation model for in-place recovery guidance (`#367` / `#371`).
/// Mirrors service-side evidence and never relaxes any acknowledgement gate.
/// When dismissible (`canDismiss == true` and not `.shot` / `.split` / `.unknown`),
/// `steps` is empty (`[]`) and `dismissActionKey` resolves to `"home_recovery_clear"` (`关闭提醒` / `Dismiss`).
public struct MachineRecoveryGuide: Equatable, Sendable {
    public static let dismissActionKey = "home_recovery_clear"

    public enum Kind: String, Equatable, Hashable, Sendable {
        case setting
        case sleepSchedule
        case cupReset
        case sleepNow
        case brewWait
        case shot
        case split
        case unknown
    }

    public struct Step: Equatable, Hashable, Sendable {
        public let labelKey: String
        public let satisfied: Bool

        public init(labelKey: String, satisfied: Bool) {
            self.labelKey = labelKey
            self.satisfied = satisfied
        }
    }

    public let kind: Kind
    public let titleKey: String
    public let bodyKey: String
    public let dismissActionKey: String
    public let pendingChange: MachineSettingChange?
    public let unsentQueueCount: Int
    public let steps: [Step]
    public let canConnect: Bool
    public let needsReconnectForBaseline: Bool
    public let canRefreshReadback: Bool
    public let refreshBusy: Bool
    public let canAcknowledge: Bool
    public let canDismiss: Bool
    public let isSplit: Bool
    public let isUnrecognized: Bool

    public init(
        kind: Kind,
        titleKey: String,
        bodyKey: String,
        dismissActionKey: String = MachineRecoveryGuide.dismissActionKey,
        pendingChange: MachineSettingChange? = nil,
        unsentQueueCount: Int = 0,
        steps: [Step],
        canConnect: Bool,
        needsReconnectForBaseline: Bool = false,
        canRefreshReadback: Bool,
        refreshBusy: Bool,
        canAcknowledge: Bool,
        canDismiss: Bool = false,
        isSplit: Bool = false,
        isUnrecognized: Bool = false
    ) {
        self.kind = kind
        self.titleKey = titleKey
        self.bodyKey = bodyKey
        self.dismissActionKey = dismissActionKey
        self.pendingChange = pendingChange
        self.unsentQueueCount = unsentQueueCount
        self.steps = steps
        self.canConnect = canConnect
        self.needsReconnectForBaseline = needsReconnectForBaseline
        self.canRefreshReadback = canRefreshReadback
        self.refreshBusy = refreshBusy
        self.canAcknowledge = canAcknowledge
        self.canDismiss = canDismiss
        self.isSplit = isSplit
        self.isUnrecognized = isUnrecognized
    }

    public static func build(
        kind: Kind,
        connectedOriginal: Bool,
        awakeIdle: Bool,
        freshEvidenceReady: Bool,
        canAcknowledge: Bool,
        canRefreshReadback: Bool,
        refreshBusy: Bool,
        pendingChange: MachineSettingChange? = nil,
        unsentQueueCount: Int = 0,
        isSplit: Bool = false,
        canDismiss: Bool = false
    ) -> MachineRecoveryGuide {
        let isUnrecognized = (kind == .unknown)
        let titleKey: String
        switch kind {
        case .setting, .split:
            titleKey = "recovery_guide_title_setting"
        case .sleepSchedule:
            titleKey = "recovery_guide_title_schedule"
        case .cupReset:
            titleKey = "recovery_guide_title_cups"
        case .sleepNow:
            titleKey = "recovery_guide_title_sleep"
        case .brewWait:
            titleKey = "recovery_guide_title_preheat"
        case .shot:
            titleKey = "recovery_guide_title_shot"
        case .unknown:
            titleKey = "recovery_guide_title_unknown"
        }

        let bodyKey: String
        switch kind {
        case .setting, .split:
            bodyKey = "recovery_guide_body_setting"
        case .sleepSchedule:
            bodyKey = "recovery_guide_body_schedule"
        case .cupReset:
            bodyKey = "recovery_guide_body_cups"
        case .sleepNow:
            bodyKey = "recovery_guide_body_sleep"
        case .brewWait:
            bodyKey = "recovery_guide_body_preheat"
        case .shot:
            bodyKey = "recovery_guide_body_shot"
        case .unknown:
            bodyKey = "recovery_guide_body_unknown"
        }

        let allowDismiss = canDismiss && !isUnrecognized && !isSplit && kind != .shot
        let steps: [Step]
        if allowDismiss {
            steps = []
        } else {
            switch kind {
            case .unknown:
                steps = []
            case .sleepNow:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_sleep_state", satisfied: freshEvidenceReady),
                ]
            case .shot:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_awake", satisfied: awakeIdle),
                ]
            case .brewWait:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_awake", satisfied: awakeIdle && freshEvidenceReady),
                ]
            case .sleepSchedule:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_awake", satisfied: awakeIdle),
                    Step(labelKey: "recovery_guide_step_schedule", satisfied: freshEvidenceReady),
                ]
            case .cupReset:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_awake", satisfied: awakeIdle),
                    Step(labelKey: "recovery_guide_step_cups", satisfied: freshEvidenceReady),
                ]
            case .setting, .split:
                steps = [
                    Step(labelKey: "recovery_guide_step_connect", satisfied: connectedOriginal),
                    Step(labelKey: "recovery_guide_step_awake", satisfied: awakeIdle),
                    Step(labelKey: "recovery_guide_step_settings", satisfied: freshEvidenceReady),
                ]
            }
        }

        let needsReconnect = connectedOriginal
            && awakeIdle
            && !freshEvidenceReady
            && !canRefreshReadback
            && !refreshBusy
            && !isUnrecognized
            && (kind == .setting || kind == .split || kind == .sleepSchedule || kind == .cupReset)

        return MachineRecoveryGuide(
            kind: kind,
            titleKey: titleKey,
            bodyKey: bodyKey,
            dismissActionKey: Self.dismissActionKey,
            pendingChange: pendingChange,
            unsentQueueCount: unsentQueueCount,
            steps: steps,
            canConnect: !connectedOriginal && !isUnrecognized,
            needsReconnectForBaseline: needsReconnect,
            canRefreshReadback: connectedOriginal && !freshEvidenceReady && canRefreshReadback && !isUnrecognized,
            refreshBusy: refreshBusy,
            canAcknowledge: canAcknowledge && !isUnrecognized,
            canDismiss: allowDismiss,
            isSplit: isSplit,
            isUnrecognized: isUnrecognized
        )
    }

    public static func fromWriteKind(_ kind: MachineWriteRecoveryState.Kind) -> Kind {
        switch kind {
        case .setting: return .setting
        case .sleepSchedule: return .sleepSchedule
        case .cupReset: return .cupReset
        case .sleepNow: return .sleepNow
        case .brewWait: return .brewWait
        case .unknown: return .unknown
        }
    }

    /// Resolves the user-visible recovery guide kind for a durable `MachineWriteRecoveryState.Kind`.
    /// Non-safety writes (`setting`, `cupReset`, `sleepSchedule`, `sleepNow`) reconcile silently in
    /// the background and return `nil` so no recovery card is surfaced.
    public static func visibleKindForWrite(
        kind: MachineWriteRecoveryState.Kind?,
        preparation: BrewPreparation.State = .idle,
        consumedByActiveShot: Bool = false
    ) -> Kind? {
        MachineRecoveryWarningPolicy.warningKind(
            kind: kind,
            preparation: preparation,
            consumedByActiveShot: consumedByActiveShot
        ).map(fromWriteKind)
    }
}

/// Monochrome Studio top-bar header presentation when pure left-lever manual extraction
/// replaces the 1/1 stage stepper (`#379`).
public enum StudioManualHeaderPresentation: Sendable {
    public struct Spec: Equatable, Hashable, Sendable {
        public let showStepper: Bool
        public let primaryTextKey: String?
        public let secondaryTextKey: String?

        public init(
            showStepper: Bool,
            primaryTextKey: String?,
            secondaryTextKey: String?
        ) {
            self.showStepper = showStepper
            self.primaryTextKey = primaryTextKey
            self.secondaryTextKey = secondaryTextKey
        }
    }

    public static func resolve(
        compactPhonePortrait: Bool,
        pureManualLeverActive: Bool
    ) -> Spec {
        guard pureManualLeverActive else {
            return Spec(showStepper: true, primaryTextKey: nil, secondaryTextKey: nil)
        }
        if compactPhonePortrait {
            return Spec(
                showStepper: false,
                primaryTextKey: "studio_manual_lever_phone_title",
                secondaryTextKey: "studio_manual_lever_phone_hint"
            )
        }
        return Spec(
            showStepper: false,
            primaryTextKey: "studio_manual_lever_mode_value",
            secondaryTextKey: "studio_manual_lever_mode_label"
        )
    }
}

/// Policy for collapsing the phone-portrait extraction action dock when pure left-lever manual
/// leaves it empty, and gating the red BLE emergency stop button (`#379`).
public enum ExtractionActionDockPolicy: Sendable {
    public static func shouldCollapseFooter(
        isPhone: Bool,
        portrait: Bool,
        pureManualLeverActive: Bool,
        scaleReadoutVisible: Bool,
        actionButtonsVisible: Bool
    ) -> Bool {
        isPhone && portrait && pureManualLeverActive && !scaleReadoutVisible && !actionButtonsVisible
    }

    /// Hardware safety gate: the red BLE emergency stop button is shown ONLY for App-initiated
    /// shots or right-lever automatic recipes (`slot 9`). Pure left-lever manual (`slot 6/7`,
    /// `!rightLeverAutoActive`) is mechanically valved and MUST hide the BLE stop button.
    public static func shouldShowEmergencyStopButton(
        appShotActiveOrUnsettled: Bool,
        rightLeverAutoActive: Bool,
        pureLeftLeverObserveOnly: Bool
    ) -> Bool {
        if rightLeverAutoActive {
            return true
        }
        return appShotActiveOrUnsettled && !pureLeftLeverObserveOnly
    }
}
