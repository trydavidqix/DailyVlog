import Foundation

/// Linked channels keep their relative levels. This is a conservative speech
/// filter for PCM, not source separation. Default recording bypasses it.
struct VoiceFilter {
    private let pole: Float
    private let attack: Float
    private let decay: Float
    private let gainAttack: Float
    private let gainRelease: Float
    private var previous = SIMD2<Float>.zero
    private var output = SIMD2<Float>.zero
    private var envelope: Float = 0
    private var gain: Float = 1

    init(sampleRate: Double) {
        let rate = sampleRate.isFinite ? min(192_000, max(8_000, sampleRate)) : 48_000
        pole = Float(exp(-2 * Double.pi * 85 / rate))
        func coefficient(_ seconds: Double) -> Float { Float(1 - exp(-1 / (rate * seconds))) }
        attack = coefficient(0.002)
        decay = coefficient(0.18)
        gainAttack = coefficient(0.008)
        gainRelease = coefficient(0.16)
    }

    mutating func process(_ left: Float, _ right: Float) -> SIMD2<Float> {
        let input = SIMD2<Float>(left.isFinite ? left : 0, right.isFinite ? right : 0)
        output = (input - previous + output) * pole
        previous = input
        let peak = max(abs(output.x), abs(output.y))
        envelope += (peak - envelope) * (peak > envelope ? attack : decay)
        // Gently attenuate quiet gaps. Never boost silence or amplify by >6 dB.
        let presence = min(1, max(0, (envelope - 0.003) / 0.017))
        let target = min(2, 0.33 / max(0.12, envelope)) * (0.18 + 0.82 * presence)
        gain += (target - gain) * (target < gain ? gainAttack : gainRelease)
        return output * min(gain, 0.97 / max(0.00001, peak))
    }
}
