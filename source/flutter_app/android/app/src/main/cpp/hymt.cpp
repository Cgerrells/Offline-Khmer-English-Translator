// Runs the Hy-MT translation model (GGUF) with llama.cpp. Called from Dart
// (lib/ai/ondevice/hymt_native.dart), one call at a time from one worker isolate;
// only hymt_cancel may be called from another thread.
#include <asm/hwcap.h>
#include <sched.h>
#include <sys/auxv.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "llama.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#define EXPORT extern "C" __attribute__((visibility("default"))) __attribute__((used))

namespace {

// The cores with the highest capacity; all of them when Android does not say.
cpu_set_t fastCores() {
    cpu_set_t fast;
    CPU_ZERO(&fast);
    int best = 0;
    for (int cpu = 0; cpu < CPU_SETSIZE; cpu++) {
        char path[80];
        snprintf(path, sizeof path, "/sys/devices/system/cpu/cpu%d/cpu_capacity", cpu);
        FILE *file = fopen(path, "r");
        if (!file) break;
        int capacity = 0;
        if (fscanf(file, "%d", &capacity) == 1 && capacity >= best) {
            if (capacity > best) CPU_ZERO(&fast);
            best = capacity;
            CPU_SET(cpu, &fast);
        }
        fclose(file);
    }
    if (CPU_COUNT(&fast) == 0) sched_getaffinity(0, sizeof fast, &fast);
    return fast;
}

// Keeps this thread, and the helper threads llama.cpp starts from it, on these cores.
struct OnCores {
    cpu_set_t before;
    bool changed;
    explicit OnCores(const cpu_set_t &cores) {
        changed = sched_getaffinity(0, sizeof before, &before) == 0 &&
                  sched_setaffinity(0, sizeof cores, &cores) == 0;
    }
    ~OnCores() {
        if (changed) sched_setaffinity(0, sizeof before, &before);
    }
};

struct Engine {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    const llama_vocab *vocab = nullptr;
    std::vector<llama_token> past;  // what the context's memory holds
    llama_token waiting = LLAMA_TOKEN_NULL;  // written, but not yet read back by the model
    cpu_set_t fast = fastCores();
    std::atomic<int32_t> request{0};
    std::atomic<int32_t> cancelled{0};

    bool stopped() const { return cancelled.load() == request.load(); }
};

void append(const Engine &e, const std::string &text, bool special, std::vector<llama_token> &out) {
    std::vector<llama_token> tokens(text.size() + 8);
    const int n = llama_tokenize(e.vocab, text.data(), (int)text.size(), tokens.data(),
                                 (int)tokens.size(), false, special);
    if (n > 0) out.insert(out.end(), tokens.begin(), tokens.begin() + n);
}

// 0 done, -1 stopped, -2 failed. The memory is emptied unless it is done.
int read(Engine &e, std::vector<llama_token> tokens) {
    const int r = llama_decode(e.ctx, llama_batch_get_one(tokens.data(), (int)tokens.size()));
    if (r == 0) {
        e.past.insert(e.past.end(), tokens.begin(), tokens.end());
        return 0;
    }
    llama_memory_seq_rm(llama_get_memory(e.ctx), 0, -1, -1);
    e.past.clear();
    return r == 2 ? -1 : -2;
}

}  // namespace

// Null when the processor is too old for this build or the model does not load.
// repack 1 is faster but keeps a private copy of the weights that Android cannot drop.
EXPORT void *hymt_open(const char *path, int32_t threads, int32_t promptThreads, int32_t context,
                       int32_t repack) {
    const unsigned long cpu = getauxval(AT_HWCAP);
    if (!(cpu & HWCAP_ASIMDDP) || !(cpu & HWCAP_ASIMDHP)) return nullptr;
    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    auto *e = new Engine();
    llama_model_params mp = llama_model_default_params();
    mp.n_gpu_layers = 0;
    mp.load_mode = LLAMA_LOAD_MODE_MMAP;
    mp.use_extra_bufts = repack != 0;
    e->model = llama_model_load_from_file(path, mp);
    if (e->model) {
        e->vocab = llama_model_get_vocab(e->model);
        llama_context_params cp = llama_context_default_params();
        cp.n_ctx = context;
        cp.n_batch = context;
        cp.n_ubatch = 128;
        cp.n_threads = threads;
        cp.n_threads_batch = promptThreads;
        cp.no_perf = true;
        cp.abort_callback = [](void *p) { return static_cast<Engine *>(p)->stopped(); };
        cp.abort_callback_data = e;
        e->ctx = llama_init_from_model(e->model, cp);
    }
    if (e->ctx) return e;
    if (e->model) llama_model_free(e->model);
    delete e;
    return nullptr;
}

EXPORT void hymt_close(void *handle) {
    auto *e = static_cast<Engine *>(handle);
    if (!e) return;
    llama_free(e->ctx);
    llama_model_free(e->model);
    delete e;
}

// Stops the request with this id (above 0) as soon as possible, also when it has not begun.
EXPORT void hymt_cancel(void *handle, int32_t request) {
    static_cast<Engine *>(handle)->cancelled.store(request);
}

// Reads the instruction and the text. Returns the number of tokens in the text, or
// -1 when cancelled, -2 when it failed, -3 when the text is too long.
EXPORT int32_t hymt_start(void *handle, int32_t request, const char *instruction, const char *text) {
    auto &e = *static_cast<Engine *>(handle);
    e.request.store(request);
    e.waiting = LLAMA_TOKEN_NULL;
    if (e.stopped()) return -1;

    std::vector<llama_token> prompt;
    append(e, "<｜hy_begin▁of▁sentence｜><｜hy_User｜>", true, prompt);
    append(e, instruction, false, prompt);
    const size_t before = prompt.size();
    append(e, text, false, prompt);
    const int32_t length = (int32_t)(prompt.size() - before);
    append(e, "<｜hy_Assistant｜>", true, prompt);
    // Leave as much room for the translation as for the text, at least.
    if (prompt.size() + std::max(length, 64) > llama_n_ctx(e.ctx)) return -3;

    // The instruction is the same every time, so the model need not read it again.
    size_t same = 0;
    while (same < e.past.size() && same + 1 < prompt.size() && e.past[same] == prompt[same]) same++;
    if (!llama_memory_seq_rm(llama_get_memory(e.ctx), 0, (llama_pos)same, -1)) {
        llama_memory_seq_rm(llama_get_memory(e.ctx), 0, -1, -1);
        same = 0;
    }
    e.past.resize(same);
    const int r = read(e, std::vector<llama_token>(prompt.begin() + same, prompt.end()));
    return r == 0 ? length : r;
}

// Writes the next piece of the translation (UTF-8 bytes, which may end inside a letter)
// to out. Returns its length, 0 at the end, -1 when cancelled, -2 when it failed, or
// -3 when there is no room left.
EXPORT int32_t hymt_next(void *handle, char *out, int32_t size) {
    auto &e = *static_cast<Engine *>(handle);
    if (e.stopped()) return -1;
    if (e.waiting != LLAMA_TOKEN_NULL) {
        if (e.past.size() >= llama_n_ctx(e.ctx)) return -3;
        const llama_token token = e.waiting;
        e.waiting = LLAMA_TOKEN_NULL;
        // Writing goes one word at a time, where a slow core only holds up the fast ones.
        const OnCores pinned(e.fast);
        if (const int r = read(e, {token})) return r;
    }
    // Always the most likely word: the same sentence gives the same translation.
    const float *scores = llama_get_logits_ith(e.ctx, -1);
    if (!scores) return -2;
    const auto best = (llama_token)(std::max_element(scores, scores + llama_vocab_n_tokens(e.vocab)) - scores);
    if (llama_vocab_is_eog(e.vocab, best)) return 0;
    const int n = llama_token_to_piece(e.vocab, best, out, size, 0, false);
    if (n <= 0) return -2;
    e.waiting = best;
    return n;
}
