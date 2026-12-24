# CRC-32 (IEEE 802.3, reflected, poly 0xEDB88320) — the exact algorithm behind
# Python's `zlib.crc32`, which the Deco TMP protocol uses for both the type-5
# packet checksum and the business-v2 body checksum.
#
# Implemented here (no std/zlib in Nim >= 2.x) so nimdeco needs no C dependency.

const CrcTable* = block:
  var t: array[256, uint32]
  for i in 0 .. 255:
    var c = uint32(i)
    for _ in 0 ..< 8:
      if (c and 1'u32) != 0:
        c = (c shr 1) xor 0xEDB88320'u32
      else:
        c = c shr 1
    t[i] = c
  t

proc crc32*(data: openArray[byte]): uint32 =
  ## CRC-32 of `data`, identical to `zlib.crc32(data) & 0xFFFFFFFF`.
  var c = 0xFFFFFFFF'u32
  for b in data:
    c = CrcTable[int((c xor uint32(b)) and 0xFF'u32)] xor (c shr 8)
  c xor 0xFFFFFFFF'u32