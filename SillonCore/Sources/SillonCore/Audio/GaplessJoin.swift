import Foundation

/// La lecture sans blanc : quand le morceau suivant de la file a la même fréquence et le même nombre de canaux,
/// le lecteur l'enchaîne sur la même platine, à l'échantillon près. Un album continu ou un live coupé en
/// morceaux se suit alors sans trou. Le raccord entre formats différents, et le fondu, viendront plus tard.
public enum GaplessJoin {

    /// Vrai si le morceau suivant peut s'enchaîner sans blanc sur celui en cours.
    ///
    /// - Le format doit être le même : la platine garde sa connexion, rien n'est rebranché.
    /// - Une fin choisie sur le morceau en cours, ou un début choisi sur le suivant, coupe le son en plein
    ///   morceau : la coupure garde son extinction et son départ adouci, comme aujourd'hui.
    /// - Une boucle ne finit jamais ; une vitesse autre que 1 n'appartient qu'au morceau en cours.
    public static func canChain(currentSampleRate: Double, currentChannels: Int, currentHasEnd: Bool,
                                nextSampleRate: Double, nextChannels: Int, nextHasStart: Bool,
                                loopActive: Bool = false, rate: Float = 1) -> Bool {
        currentSampleRate > 0 && currentSampleRate == nextSampleRate
            && currentChannels > 0 && currentChannels == nextChannels
            && !currentHasEnd && !nextHasStart && !loopActive && rate == 1
    }
}
