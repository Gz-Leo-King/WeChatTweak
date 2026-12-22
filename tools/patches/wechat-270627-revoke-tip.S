// WeChat 4.2.1 (270627), arm64: retain other people's messages and native recall notices.
// Patch site: 0x41326c8; verified zero-filled __text space: 0x528fb58 (348 bytes).
// Based on the independently verified patch layout in zengtianli/WeChatTweak (AGPL-3.0):
// https://github.com/zengtianli/WeChatTweak/blob/master/tools/patches/wechat-270627-keeptip-self-recall.s
// Unlike that implementation, inspect only the successfully parsed replacemsg prefix,
// not arbitrary text in the original XML (which can contain other people's nicknames).
// x19: parsed message; +0x1c8: newmsgid; +0x1d0: libc++ string replacemsg.
// w20 bit 0: invalid/missing replacemsg. The overwritten instruction is eor w19,w20,#1.
// Other languages still retain messages, but self-recall identification is Chinese/English only.

.text
.p2align 2
.globl _wechat_recall_marker_270627
_wechat_recall_marker_270627:
.Lpayload:
    tbnz    w20, #0, .Ldone       // Invalid node: do not dereference a cached XML string.
    add     x8, x19, #0x1d0
    ldrsb   w9, [x8, #23]
    tbnz    w9, #31, .Llong
    ldrb    w10, [x8, #23]
    b       .Ltext
.Llong:
    ldr     x10, [x8, #8]
    ldr     x8, [x8]
.Ltext:
    cmp     x10, #9
    b.lo    .Lclear
    ldrh    w9, [x8]
    mov     w11, #0xbde4         // First two UTF-8 bytes of 你.
    cmp     w9, w11
    b.ne    .Lenglish
    ldrb    w9, [x8, #2]
    cmp     w9, #0xa0
    b.ne    .Lclear
    ldr     w9, [x8, #3]
    mov     w11, #0x92e6
    movk    w11, #0xe5a4, lsl #16  // 撤 + first byte of 回.
    cmp     w9, w11
    b.eq    .Lhui
    mov     w11, #0x94e6
    movk    w11, #0xe5b6, lsl #16  // 收 + first byte of 回.
    cmp     w9, w11
    b.eq    .Lhui
    mov     w11, #0x9be5
    movk    w11, #0xe69e, lsl #16  // 回 + first byte of 收.
    cmp     w9, w11
    b.ne    .Lclear
    ldrh    w9, [x8, #7]
    mov     w11, #0xb694
    cmp     w9, w11
    b.eq    .Ldone
    b       .Lclear
.Lhui:
    ldrh    w9, [x8, #7]
    mov     w11, #0x9e9b
    cmp     w9, w11
    b.eq    .Ldone
    b       .Lclear
.Lenglish:
    cmp     x10, #12
    b.lo    .Lclear
    ldr     w9, [x8]
    mov     w11, #0x6f59
    movk    w11, #0x2075, lsl #16  // "You "
    cmp     w9, w11
    b.ne    .Lclear
    ldr     w9, [x8, #4]
    mov     w11, #0x6572
    movk    w11, #0x6163, lsl #16  // "reca"
    cmp     w9, w11
    b.ne    .Lclear
    ldr     w9, [x8, #8]
    mov     w11, #0x6c6c
    movk    w11, #0x6465, lsl #16  // "lled"
    cmp     w9, w11
    b.ne    .Lclear
    cmp     x10, #12
    b.eq    .Ldone
    ldrb    w9, [x8, #12]
    cmp     w9, #0x20            // Avoid treating "You recalledly..." as self-recall.
    b.eq    .Ldone
.Lclear:
    str     xzr, [x19, #0x1c8]   // No local message has ID 0; keep the original content.
.Ldone:
    eor     w19, w20, #1        // Replay the original instruction exactly.
#ifdef WECHATTWEAK_MARKER_TEST
    ret
#else
    b       .Lpayload + (0x41326cc - 0x528fb58)
#endif
    .space  348 - (. - .Lpayload), 0

#ifdef WECHATTWEAK_MARKER_TEST
// Native test wrapper only, not included in the binary patch.
.globl _wechattweak_test_marker
_wechattweak_test_marker:
    stp     x19, x20, [sp, #-32]!
    stp     x29, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      _wechat_recall_marker_270627
    mov     w0, w19
    ldp     x29, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
#endif
