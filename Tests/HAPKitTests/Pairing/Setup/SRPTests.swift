import Testing
@testable import HAPKit

// The SRP vectors use the inputs of the HAP specification's SRP test vectors
// (alice / password123, fixed salt and private keys). The expected values were
// computed with an independent Python reference using native big integers.

private func bytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex)
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}

private func big(_ hex: String) -> BigUInt { BigUInt(bytes: bytes(hex)) }

// MARK: - BigUInt

@Test func bigUIntRoundTripsBytes() {
    let value = BigUInt(bytes: [0x00, 0x00, 0x01, 0x02, 0x03])
    #expect(value.bytes == [0x01, 0x02, 0x03])
    #expect(value.bytes(count: 5) == [0x00, 0x00, 0x01, 0x02, 0x03])
    #expect(BigUInt(bytes: [UInt8]()).isZero)
}

@Test func bigUIntArithmeticMatchesPython() {
    let a = big("fedcba98765432100123456789abcdefffffffffffffffff")
    let b = big("1234567890abcdef1122334455667788")
    let m = big("7fffffffffffffffffffffffffffffff") // 2^127 - 1
    #expect(a * b == big("121fa00acd77d7423490f42b01840f17bf258bf25976679d0b4c131c2cf42990eeddccbbaa998878"))
    #expect(a % b == big("c3d728fd105348c53cb43048bf3727"))
    #expect(a.power(b, modulo: m) == big("6c8bbc6dfcb7021d3e254ea6a53b08ae"))
    #expect((a + b) - b == a)
}

// MARK: - SRP

private let salt = bytes("beb25379d1a8581eb5a727673a2441ee")
private let serverSecret = bytes("e487cb59d31ac550471e81f00f6928e01dda08e974a004f49e61f5d105284d20")

private let expectedVerifier =
    "9b5e061701ea7aeb39cf6e3519655a853cf94c75caf2555ef1faf759bb79cb477014e04a88d68ffc05323891d4c205b8de81c2f203d8fad1"
    + "b24d2c109737f1bebbd71f912447c4a03c26b9fad8edb3e780778e302529ed1ee138ccfc36d4ba313cc48b14ea8c22a0186b222e655f2d"
    + "f5603fd75df76b3b08ff8950069add03a754ee4ae88587cce1bfde36794dbae4592b7b904f442b041cb17aebad1e3aebe3cbe99de65f4b"
    + "b1fa00b0e7af06863db53b02254ec66e781e3b62a8212c86beb0d50b5ba6d0b478d8c4e9bbcec21765326fbd14058d2bbde2c33045f038"
    + "73e53948d78b794f0790e48c36aed6e880f557427b2fc06db5e1e2e1d7e661ac482d18e528d7295ef7437295ff1a72d402771713f16876"
    + "dd050ae5b7ad53ccb90855c93956648358adfd966422f52498732d68d1d7fbef10d78034ab8dcb6f0fcf885cc2b2ea2c3e6ac86609ea05"
    + "8a9da8cc63531dc915414df568b09482ddac1954dec7eb714f6ff7d44cd5b86f6bd115810930637c01d0f6013bc9740fa2c633ba89"

private let clientPublicKey = bytes(
    "fab6f5d2615d1e323512e7991cc37443f487da604ca8c9230fcb04e541dce6280b27ca4680b0374f179dc3bdc7553fe62459798c701ad864"
    + "a91390a28c93b644adbf9c00745b942b79f9012a21b9b78782319d83a1f8362866fbd6f46bfc0ddb2e1ab6e4b45a9906b82e37f05d6f97f6"
    + "a3eb6e182079759c4f6847837b62321ac1b4fa68641fcb4bb98dd697a0c73641385f4bab25b793584cc39fc8d48d4bd867a9a3c10f8ea121"
    + "70268e34fe3bbe6ff89998d60da2f3e4283cbec1393d52af724a57230c604e9fbce583d7613e6bffd67596ad121a8707eec4694495703368"
    + "6a155f644d5c5863b48f61bdbf19a53eab6dad0a186b8c152e5f5d8cad4b0ef8aa4ea5008834c3cd342e5e0f167ad04592cd8bd279639398"
    + "ef9e114dfaaab919e14e850989224ddd98576d79385d2210902e9f9b1f2d86cfa47ee244635465f71058421a0184be51dd10cc9d079e6f16"
    + "04e7aa9b7cf7883c7d4ce12b06ebe16081e23f27a231d18432d7d1bb55c28ae21ffcf005f57528d15a88881bb3bbb7fe"
)

private let expectedServerPublicKey =
    "40f57088a482d4c7733384fe0d301fddca9080ad7d4f6fdf09a01006c3cb6d562e41639ae8fa21de3b5dba7585b275589bdb279863c56280"
    + "7b2b99083cd1429cdbe89e25bfbd7e3cad3173b2e3c5a0b174da6d5391e6a06e465f037a4006254839a56bf76da84b1c94e0ae208576156f"
    + "e5c140a4ba4ffc9e38c3b07b88845fc6f7ddda93381fe0ca6084c4cd2d336e5451c464ccb6ec65e7d16e548a273e826284af2559b6264274"
    + "215960fff47bdd63d3aff064d6137af769661c9d4fee47382603c88eaa0980581d07758461b777e4356dda5835198b51feea308d70f75450"
    + "b71675c08c7d8302fd7539dd1ff2a11cb4258aa70d234436aa42b6a0615f3f915d55cc3b966b2716b36e4d1a06ce5e5d2ea3bee5a1270e87"
    + "51da45b60b997b0ffdb0f9962fee4f03bee780ba0a845b1d9271421783ae6601a61ea2e342e4f2e8bc935a409ead19f221bd1b74e2964dd1"
    + "9fc845f60efc09338b60b6b256d8cac889cca306cc370a0b18c8b886e95da0af5235fef4393020d2b7f3056904759042"

private let clientProof = bytes(
    "5f7c14ab57ed0e94fd1d78c6b4dd09ed7e340b7e05d419a9fd760f6b35e523d1310777a1ae1d2826f596f3a85116cc457c7c964d4f44ded5"
    + "559da818c88b617f"
)

private func makeServer(password: String = "password123") -> SRPServer {
    SRPServer(username: "alice", password: password, salt: salt, secret: serverSecret)
}

@Test func srpGroupIsThe3072BitPrime() {
    #expect(SRPGroup.rfc5054_3072.prime.bitWidth == 3072)
    #expect(SRPGroup.rfc5054_3072.byteCount == 384)
}

@Test func srpServerComputesVerifierAndPublicKey() {
    let server = makeServer()
    #expect(server.verifier.bytes(count: 384) == bytes(expectedVerifier))
    #expect(server.publicKey == bytes(expectedServerPublicKey))
}

@Test func srpServerAcceptsValidClientProof() throws {
    let (sessionKey, serverProof) = try makeServer().verify(clientPublicKey: clientPublicKey, clientProof: clientProof)
    #expect(sessionKey == bytes(
        "5cbc219db052138ee1148c71cd4498963d682549ce91ca24f098468f06015beb6af245c2093f98c3651bca83ab8cab2b580bbf02184fefdf"
        + "26142f73df95ac50"
    ))
    #expect(serverProof == bytes(
        "2fa0e81f5cb73b88fa0964270f321dd641f2227a5d805c40f1bfe96aaf6a19ffce8e23287965a39eab9d5a02215f89e128177ed2c4f103e6"
        + "55a045531bcbf7ad"
    ))
}

@Test func srpServerRejectsWrongPassword() {
    #expect(throws: SRPError.authenticationFailed) {
        try makeServer(password: "wrong").verify(clientPublicKey: clientPublicKey, clientProof: clientProof)
    }
}

@Test func srpServerRejectsDegenerateClientKey() {
    let server = makeServer()
    let zero = [UInt8](repeating: 0, count: 384)
    let prime = SRPGroup.rfc5054_3072.prime.bytes(count: 384)
    #expect(throws: SRPError.invalidClientPublicKey) { try server.verify(clientPublicKey: zero, clientProof: clientProof) }
    #expect(throws: SRPError.invalidClientPublicKey) { try server.verify(clientPublicKey: prime, clientProof: clientProof) }
}

@Test func srpServerUsesRandomSaltAndSecretByDefault() {
    let first = SRPServer(password: "031-45-154")
    let second = SRPServer(password: "031-45-154")
    #expect(first.username == "Pair-Setup")
    #expect(first.salt.count == 16)
    #expect(first.salt != second.salt)
    #expect(first.publicKey != second.publicKey)
}
