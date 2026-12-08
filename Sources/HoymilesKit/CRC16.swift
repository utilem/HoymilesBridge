/// CRC-16/MODBUS (poly 0x8005 reflected = 0xA001, init 0xFFFF, no final XOR).
///
/// This is what hoymiles-wifi computes with
/// `crcmod.mkCrcFun(0x18005, rev=True, initCrc=0xFFFF, xorOut=0x0000)`.
enum CRC16 {
    static func modbus<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }
}
