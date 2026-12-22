// Run on Apple Silicon:
// xcrun clang++ -std=c++17 -DWECHATTWEAK_MARKER_TEST tools/test_revoke_tip.cpp \
//   tools/patches/wechat-270627-revoke-tip.S -o .build/test-revoke-tip && .build/test-revoke-tip
// Exercises our exact assembly with synthetic messages; never loads or starts WeChat.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <string>

struct ParsedMessage {
    std::byte padding[0x1c8]{};
    std::uint64_t newmsgid = 123456789;
    std::string replacemsg;
};
static_assert(offsetof(ParsedMessage, newmsgid) == 0x1c8);
static_assert(offsetof(ParsedMessage, replacemsg) == 0x1d0);
static_assert(sizeof(std::string) == 24, "Tests require Apple's libc++ string layout");
extern "C" std::uint32_t wechattweak_test_marker(void *, std::uint32_t);

int main() {
    struct Case { const char *text; bool self; std::uint32_t invalid = 0; };
    const Case cases[] = {
        {"", false}, {"x", false}, {"Alice recalled a message", false},
        {"小王撤回了一条消息", false},
        {"你撤回", true}, {"你收回", true}, {"你回收", true},
        {"你撤回了一条消息", true}, {"你收回了一条消息", true},
        {"你回收了一条消息", true},
        {"You recalled", true}, {"You recalled a message", true},
        {"You recalled a message with a long label", true},
        {"小王的昵称包含你撤回，撤回了一条消息", false},
        {"\"You recalled\" recalled a message", false},
        {"Bob mentioned You recalled a message", false},
        {"<sysmsg><session>你撤回</session><replacemsg>Alice recalled</replacemsg></sysmsg>", false},
        {"你撤？了一条消息", false}, {"You recalledly a message", false},
        {"You recall", false}, {"你撤回", true, 1},
        {"cached XML must not be inspected", true, 1},
    };
    for (const auto &test : cases) {
        ParsedMessage message;
        message.replacemsg = test.text;
        const auto result = wechattweak_test_marker(&message, test.invalid);
        const auto expected = (test.self || test.invalid) ? 123456789ULL : 0ULL;
        if (message.newmsgid != expected || result != (test.invalid ^ 1)) {
            std::fprintf(stderr, "FAILED: %s (id=%llu, result=%u)\n", test.text,
                         static_cast<unsigned long long>(message.newmsgid), result);
            return 1;
        }
        if (message.replacemsg != test.text) {
            std::fprintf(stderr, "FAILED: recall notice text was modified\n");
            return 1;
        }
    }
    std::printf("Passed %zu native ARM64 recall-marker cases.\n", sizeof(cases) / sizeof(cases[0]));
    return 0;
}
