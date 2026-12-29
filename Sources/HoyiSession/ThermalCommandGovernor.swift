import Foundation

/// Exact replica of HOYI firmware `1.1.4` / `1.1.6` heater control loop (`0x0800BFFC` + `0x0800BED0`).
///
/// Firmware executes every 600 ms (`6 × 100 ms` main ticks) and computes PWM duty in `[0.0, 1.0]`:
/// - When brewing (`S+0x28 == 2`): `Kp = 20, Ki = 100, I_limit = 15%`, plus forced `100%` override
///   whenever `flow > 2.5 mL/s && T_ntc < T_set` (`0x0800C1B8`).
/// - When idle (`S+0x28 != 2`, 3-way solenoid vented): piecewise PI by error `e = T_set - T_ntc`:
///   - `e <= -0.1`: integral reset to 0, output `0%`
///   - `-0.1 < e < 1.0`: `Kp = 23, Ki = 0.5, I_limit = 3%`
///   - `1.0 <= e < 1.5`: `Kp = 10, Ki = 2.0, I_limit = 15%`
///   - `1.5 <= e < 10.0`: `Kp = 5, Ki = 2.0, I_limit = 10%`
///   - `e >= 10.0`: direct `100%` bang-bang (bypasses PI)
public final class FirmwareHeaterPiModel {
    public static let piPeriodSec: Double = 0.6

    private var integralAccum: Double
    private var accumSec: Double
    private var lastDuty: Double

    public var currentDuty: Double { lastDuty }
    public var currentIntegral: Double { integralAccum }

    public init(integralAccum: Double = 0.0, accumSec: Double = 0.0, lastDuty: Double = 0.05) {
        self.integralAccum = integralAccum
        self.accumSec = accumSec
        self.lastDuty = lastDuty
    }

    public func copy() -> FirmwareHeaterPiModel {
        FirmwareHeaterPiModel(
            integralAccum: integralAccum,
            accumSec: accumSec,
            lastDuty: lastDuty
        )
    }

    public func step(
        dtSec: Double,
        setpointC: Double,
        tempC: Double,
        isBrewing: Bool,
        flowMlPerSec: Double
    ) -> Double {
        accumSec += dtSec
        if accumSec + 1e-9 >= Self.piPeriodSec {
            accumSec -= Self.piPeriodSec
            let error = setpointC - tempC
            let outPct: Double
            if isBrewing {
                var pct = runPi(error: error, kp: 20.0, ki: 100.0, iLimitPct: 15.0)
                if flowMlPerSec > 2.5 && tempC < setpointC {
                    pct = 100.0
                }
                outPct = pct
            } else {
                if error < 1.0 {
                    outPct = runPi(error: error, kp: 23.0, ki: 0.5, iLimitPct: 3.0)
                } else if error < 1.5 {
                    outPct = runPi(error: error, kp: 10.0, ki: 2.0, iLimitPct: 15.0)
                } else if error < 10.0 {
                    outPct = runPi(error: error, kp: 5.0, ki: 2.0, iLimitPct: 10.0)
                } else {
                    outPct = 100.0
                }
            }
            lastDuty = min(max(outPct / 100.0, 0.0), 1.0)
        }
        return lastDuty
    }

    private func runPi(error: Double, kp: Double, ki: Double, iLimitPct: Double) -> Double {
        if error <= -0.1 {
            integralAccum = 0.0
            return 0.0
        }
        let pTerm = kp * error
        let lim = 100.0 * iLimitPct
        integralAccum = min(max(integralAccum + ki * error, -lim), lim)
        return min(max(pTerm + integralAccum / 100.0, 0.0), 100.0)
    }
}

/// 2-node grey-box Kalman thermal observer (`x = [T_core, T_ntc]`) + transport-delay FIFO buffers,
/// fitted directly to real HOYI thermoblock hardware logs (`0.422 °C` open-loop RMSE over 172 s).
///
/// Physical ODE (integrated via 0.2 s RK2 sub-steps):
/// ```
/// dT_core/dt = kHeat * u(t - L_u) - kFlow * F(t - L_f) * (T_core - T_in)
///              - k12 * (T_core - T_ntc) - kAmb * (T_core - T_amb)
/// dT_ntc/dt  = k21 * (T_core - T_ntc) - kF2 * F(t - L_f) * (T_ntc - T_in)
///              - kAmb * (T_ntc - T_amb)
/// ```
public final class GreyBoxThermalObserver {
    public struct ForecastResult: Equatable, Sendable {
        public let peakC: Double
        public let endC: Double

        public init(peakC: Double, endC: Double) {
            self.peakC = peakC
            self.endC = endC
        }
    }

    public static let stepSec: Double = 0.2
    public static let maxCatchupSec: Double = 5.0
    public static let defaultHorizonSec: Double = 18.0

    // Fitted real-machine HOYI thermoblock parameters (70e562f2, 172s open-loop RMSE = 0.422 °C)
    public static let kHeat: Double = 1.24083
    public static let kFlow: Double = 0.00349
    public static let k12: Double = 0.04380
    public static let k21: Double = 0.07593
    public static let kF2: Double = 0.00076
    public static let kAmb: Double = 0.00060
    public static let tIn: Double = 22.0
    public static let tAmb: Double = 25.0
    public static let uDelaySteps: Int = 25 // 4.91 s / 0.2 s (FIFO length = uDelaySteps + 1)
    public static let fDelaySteps: Int = 22 // 4.50 s / 0.2 s (FIFO length = fDelaySteps + 1)

    // 2-state Kalman noise covariances (per 0.2 s step)
    public static let qCore: Double = 0.08
    public static let qNtc: Double = 0.002
    public static let rMeas: Double = 0.09

    private var initialized: Bool = false
    private var lastObservedMs: Int64 = 0

    // State vector x = [T_core, T_ntc]
    private var tCore: Double = 93.0
    private var tNtc: Double = 93.0

    // 2x2 symmetric error covariance P = [[p00, p01], [p01, p11]]
    private var p00: Double = 2.0
    private var p01: Double = 0.0
    private var p11: Double = 0.1

    private let pi = FirmwareHeaterPiModel()
    private var uDelayBuf: [Double] = []
    private var uHead: Int = 0
    private var fDelayBuf: [Double] = []
    private var fHead: Int = 0

    public var isInitialized: Bool { initialized }
    public var estimatedCoreC: Double { tCore }
    public var estimatedNtcC: Double { tNtc }

    public init() {}

    public func reset() {
        initialized = false
        lastObservedMs = 0
        uDelayBuf.removeAll(keepingCapacity: true)
        uHead = 0
        fDelayBuf.removeAll(keepingCapacity: true)
        fHead = 0
    }

    /// Ingests a live corrected NTC sample (`tempC`), active firmware setpoint `S+0xF0` (`activeSetpointC`),
    /// brewing flag (`isBrewing`), and machine pump flow (`flowMlPerSec`) at monotonic `nowMs`.
    public func observe(
        tempC: Double,
        activeSetpointC: Double,
        isBrewing: Bool,
        flowMlPerSec: Double,
        nowMs: Int64
    ) {
        if !initialized {
            initializeAt(tempC: tempC, nowMs: nowMs)
            return
        }
        let rawDtSec = Double(nowMs - lastObservedMs) / 1000.0
        if rawDtSec < 0.05 { return }
        let clampedDtSec = min(rawDtSec, Self.maxCatchupSec)
        let steps = max(1, Int((clampedDtSec / Self.stepSec).rounded(.toNearestOrEven)))
        let dt = clampedDtSec / Double(steps)
        let clampedFlow = min(max(flowMlPerSec, 0.0), 15.0)
        for i in 0..<steps {
            let isFinalSubStep = (i == steps - 1)
            stepKalman(
                dt: dt,
                tMeas: isFinalSubStep ? tempC : nil,
                setpointC: activeSetpointC,
                isBrewing: isBrewing,
                flow: clampedFlow
            )
        }
        lastObservedMs = nowMs
    }

    /// Predicts the idle (`flow = 0`) temperature trajectory over `horizonSec` when holding
    /// `0x11 brewWait = holdSetpointC` for `holdSec` and then switching to `afterSetpointC`.
    public func forecastIdle(
        holdSetpointC: Double,
        holdSec: Double,
        afterSetpointC: Double,
        horizonSec: Double = defaultHorizonSec
    ) -> ForecastResult {
        guard initialized, !uDelayBuf.isEmpty, !fDelayBuf.isEmpty else {
            return ForecastResult(peakC: tNtc, endC: tNtc)
        }
        let totalSteps = max(1, Int((horizonSec / Self.stepSec).rounded(.toNearestOrEven)))
        let holdSteps = min(max(Int((holdSec / Self.stepSec).rounded(.toNearestOrEven)), 0), totalSteps)

        var th = tCore
        var tn = tNtc
        let piSim = pi.copy()
        var uBuf = uDelayBuf
        var uIdx = uHead
        var fBuf = fDelayBuf
        var fIdx = fHead

        var peak = tn
        for k in 0..<totalSteps {
            let cmd = (k < holdSteps) ? holdSetpointC : afterSetpointC
            let uNow = piSim.step(
                dtSec: Self.stepSec,
                setpointC: cmd,
                tempC: tn,
                isBrewing: false,
                flowMlPerSec: 0.0
            )
            let uDel = uBuf[uIdx]
            uBuf[uIdx] = uNow
            uIdx = (uIdx + 1) % uBuf.count

            let fDel = fBuf[fIdx]
            fBuf[fIdx] = 0.0
            fIdx = (fIdx + 1) % fBuf.count

            let next = rk2Step(th: th, tn: tn, u: uDel, flow: fDel, dt: Self.stepSec)
            th = next.th
            tn = next.tn
            if tn > peak {
                peak = tn
            }
        }
        return ForecastResult(peakC: peak, endC: tn)
    }

    private func initializeAt(tempC: Double, nowMs: Int64) {
        tNtc = tempC
        tCore = tempC + (Self.kAmb / Self.k21) * (tempC - Self.tAmb)
        p00 = 2.0
        p01 = 0.0
        p11 = 0.1
        let rawEq = (Self.kAmb * (tCore - Self.tAmb) + Self.k12 * (tCore - tNtc)) / Self.kHeat
        let uEq = min(max(rawEq, 0.0), 0.25)
        uDelayBuf = Array(repeating: uEq, count: Self.uDelaySteps + 1)
        uHead = 0
        fDelayBuf = Array(repeating: 0.0, count: Self.fDelaySteps + 1)
        fHead = 0
        lastObservedMs = nowMs
        initialized = true
    }

    private func stepKalman(
        dt: Double,
        tMeas: Double?,
        setpointC: Double,
        isBrewing: Bool,
        flow: Double
    ) {
        let uNow = pi.step(
            dtSec: dt,
            setpointC: setpointC,
            tempC: tMeas ?? tNtc,
            isBrewing: isBrewing,
            flowMlPerSec: flow
        )
        let uDel = uDelayBuf[uHead]
        uDelayBuf[uHead] = uNow
        uHead = (uHead + 1) % uDelayBuf.count

        let fDel = fDelayBuf[fHead]
        fDelayBuf[fHead] = flow
        fHead = (fHead + 1) % fDelayBuf.count

        // 1. State predict via RK2
        let pred = rk2Step(th: tCore, tn: tNtc, u: uDel, flow: fDel, dt: dt)

        // 2. Covariance predict: P_pred = F * P * F^T + Q
        let f00 = 1.0 + dt * (-Self.kFlow * fDel - Self.k12 - Self.kAmb)
        let f01 = dt * Self.k12
        let f10 = dt * Self.k21
        let f11 = 1.0 + dt * (-Self.k21 - Self.kF2 * fDel - Self.kAmb)

        let a00 = f00 * p00 + f01 * p01
        let a01 = f00 * p01 + f01 * p11
        let a10 = f10 * p00 + f11 * p01
        let a11 = f10 * p01 + f11 * p11

        let dtScale = dt / Self.stepSec
        let pp00 = a00 * f00 + a01 * f01 + Self.qCore * dtScale
        let pp01 = a00 * f10 + a01 * f11
        let pp11 = a10 * f10 + a11 * f11 + Self.qNtc * dtScale

        guard let tMeas else {
            tCore = pred.th
            tNtc = pred.tn
            p00 = pp00
            p01 = pp01
            p11 = pp11
            return
        }

        // 3. Measurement update: y = T_ntc (H = [0, 1])
        let innov = tMeas - pred.tn
        let s = pp11 + Self.rMeas
        let k0 = pp01 / s
        let k1 = pp11 / s

        tCore = min(max(pred.th + k0 * innov, 20.0), 125.0)
        tNtc = min(max(pred.tn + k1 * innov, 20.0), 120.0)
        p00 = max(1e-5, pp00 - k0 * pp01)
        p01 = pp01 - k0 * pp11
        p11 = max(1e-5, pp11 - k1 * pp11)
    }

    private func rk2Step(th: Double, tn: Double, u: Double, flow: Double, dt: Double) -> (th: Double, tn: Double) {
        let dh1 = Self.kHeat * u - Self.kFlow * flow * (th - Self.tIn) - Self.k12 * (th - tn) - Self.kAmb * (th - Self.tAmb)
        let dn1 = Self.k21 * (th - tn) - Self.kF2 * flow * (tn - Self.tIn) - Self.kAmb * (tn - Self.tAmb)
        let thMid = th + 0.5 * dt * dh1
        let tnMid = tn + 0.5 * dt * dn1
        let dh2 = Self.kHeat * u - Self.kFlow * flow * (thMid - Self.tIn) - Self.k12 * (thMid - tnMid) - Self.kAmb * (thMid - Self.tAmb)
        let dn2 = Self.k21 * (thMid - tnMid) - Self.kF2 * flow * (tnMid - Self.tIn) - Self.kAmb * (tnMid - Self.tAmb)
        return (th + dt * dh2, tn + dt * dn2)
    }
}

/// Two-Sided Reference / Command Governor for HOYI Studio Mode inter-pour thermal recovery.
///
/// - **Predictive Boost** (`targetC + 1 .. maxPreheatC`): selects the highest integer setpoint
///   whose 2 s hold + coast-up peak stays within `targetC + 0.25 °C`.
/// - **Active 0%-PWM Brake** (`max(75, floor(T_meas) - 2)`): cuts idle PI to `0%` when stored
///   core heat is already sufficient to coast to `targetC`.
/// - **Pre-Pour Clean Restore**: ~1.2 s before `nextRunAtMs`, restores `S+0xF0` back to `targetC`
///   (or cancels via `0` when `targetC == boilerSetpointC`).
public final class ThermalCommandGovernor: Sendable {
    public static let minBrewWaitC: Int = 75
    public static let maxPreheatC: Int = 96
    public static let prePourRestoreWindowMs: Int64 = 1_200
    public static let minCommandDwellMs: Int64 = 2_000
    public static let zeroHeatPeakMarginC: Double = 0.05
    public static let holdTargetOvershootMarginC: Double = 0.30
    public static let boostPeakMarginC: Double = 0.25
    public static let boostHoldEvalSec: Double = 2.0
    public static let boostDeficitThresholdC: Double = 0.50

    private init() {}

    /// Computes the desired `0x11 brewWait` command (`75..96`, or higher only when explicitly requested
    /// by `maxCommandC` for firmware supporting targets above 96 °C) for an active drawdown rest.
    public static func chooseRestSetpoint(
        observer: GreyBoxThermalObserver,
        measuredTempC: Double,
        targetC: Int,
        remainingToDueMs: Int64,
        maxCommandC: Int = maxPreheatC
    ) -> Int {
        let clampedTarget = min(max(targetC, minBrewWaitC), 105)
        let clampedMax = min(max(maxCommandC, clampedTarget), 105)
        let brakeC = min(max(Int(floor(measuredTempC)) - 2, minBrewWaitC), clampedMax)

        if !observer.isInitialized {
            return min(max(targetC, minBrewWaitC), clampedMax)
        }

        let remSec = max(0.0, Double(remainingToDueMs) / 1000.0)
        let horizonSec = min(22.0, max(15.0, remSec + 4.0))

        // 1. Check pure 0%-PWM coast-up trajectory first.
        let zeroHeat = observer.forecastIdle(
            holdSetpointC: Double(brakeC),
            holdSec: 0.0,
            afterSetpointC: Double(brakeC),
            horizonSec: horizonSec
        )
        if zeroHeat.peakC >= Double(targetC) + zeroHeatPeakMarginC {
            if measuredTempC <= Double(targetC) + zeroHeatPeakMarginC && zeroHeat.endC < Double(targetC) - 0.30 {
                return min(max(targetC, minBrewWaitC), clampedMax)
            } else {
                return brakeC
            }
        }

        // 2. Check holding steady targetC: if firmware idle PI will overshoot, apply 0%-PWM brake.
        let steadyTarget = observer.forecastIdle(
            holdSetpointC: Double(targetC),
            holdSec: horizonSec,
            afterSetpointC: Double(targetC),
            horizonSec: horizonSec
        )
        if steadyTarget.peakC >= Double(targetC) + holdTargetOvershootMarginC {
            return brakeC
        }

        // 3. Thermal deficit exists: only boost above targetC when at least 0.5°C below target.
        if measuredTempC >= Double(targetC) - boostDeficitThresholdC {
            return min(max(targetC, minBrewWaitC), clampedMax)
        }
        var bestCmd = min(max(targetC, minBrewWaitC), clampedMax)
        if targetC + 1 <= clampedMax {
            for cand in (targetC + 1)...clampedMax {
                let forecast = observer.forecastIdle(
                    holdSetpointC: Double(cand),
                    holdSec: boostHoldEvalSec,
                    afterSetpointC: Double(brakeC),
                    horizonSec: horizonSec
                )
                if forecast.peakC <= Double(targetC) + boostPeakMarginC {
                    bestCmd = cand
                }
            }
        }
        return bestCmd
    }

    /// Predicts the coast-up peak (°C) under zero additional heating (`0% PWM`) over the next 12 s.
    public static func predictedZeroHeatPeakC(
        observer: GreyBoxThermalObserver,
        measuredTempC: Double
    ) -> Double {
        if !observer.isInitialized { return measuredTempC }
        let brakeC = min(max(Int(floor(measuredTempC)) - 2, minBrewWaitC), maxPreheatC)
        return observer.forecastIdle(
            holdSetpointC: Double(brakeC),
            holdSec: 0.0,
            afterSetpointC: Double(brakeC),
            horizonSec: 12.0
        ).peakC
    }
}
