#import "LlamaBridge.h"
#import "llama.h"
#include <cstring>
#include <cstdarg>
#include <vector>
#include <string>
#include <sys/stat.h>

@interface LlamaBridge () { NSString * _lastOutput; }
@end
@implementation LlamaBridge
- (instancetype)init {
    if (self = [super init]) { _lastOutput = @""; llama_backend_init(); }
    return self;
}
- (NSString *)lastOutput { return _lastOutput ?: @""; }

static void L(NSMutableString *s, NSString *fmt, ...) {
    va_list a; va_start(a, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:a]; va_end(a);
    [s appendFormat:@"%@\n", line];
    NSLog(@"[v2] %@", line);
}

- (NSString *)runMinimalTestWithModelPath:(NSString *)path {
    NSMutableString *log = [NSMutableString string];
    _lastOutput = @"";
    [log appendString:@"========== v2 MINIMAL TEST START ==========\n"];
    L(log, @"HEADER LLAMA_SESSION_VERSION=%d STATE=%d (b4999 expect 9/2)", LLAMA_SESSION_VERSION, LLAMA_STATE_SEQ_VERSION);
    L(log, @"sizeof(model_params)=%zu ctx=%zu batch=%zu", sizeof(struct llama_model_params), sizeof(struct llama_context_params), sizeof(struct llama_batch));

    L(log, @"GGUF path=%@", path);
    struct stat st; long long sz=0;
    if (stat([path fileSystemRepresentation], &st)==0) sz=st.st_size;
    L(log, @"GGUF size=%lld bytes (%.2f MB)", sz, sz/1024.0/1024.0);
    if (sz<=0) { L(log,@"ERROR: 文件不存在"); return log; }

    const int CTX=1024, MAXTOK=64, NGL=0;
    L(log, @"PARAMS ctx=%d max_tokens=%d gpu_layers=0(CPU) temp=0 top_p=1 (greedy)", CTX, MAXTOK);

    // 官方默认参数（避免手填遗漏字段）
    struct llama_model_params mp = llama_model_default_params();
    mp.n_gpu_layers = NGL;
    L(log, @"loading model (CPU)...");
    struct llama_model *model = llama_model_load_from_file([path fileSystemRepresentation], mp);
    if (!model) { L(log,@"ERROR: load NULL"); return log; }
    char desc[512]={0}; llama_model_desc(model, desc, sizeof(desc));
    L(log, @"arch/desc=%s", desc);
    const struct llama_vocab *vocab = llama_model_get_vocab(model);
    int nv = llama_vocab_n_tokens(vocab);
    L(log, @"n_vocab=%d BOS=%d EOS=%d", nv, llama_vocab_bos(vocab), llama_vocab_eos(vocab));

    struct llama_context_params cp = llama_context_default_params();
    cp.n_ctx = CTX;
    cp.n_batch = 1024;   // 官方示例值
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    struct llama_context *ctx = llama_init_from_model(model, cp);
    if (!ctx) { L(log,@"ERROR: context NULL"); llama_model_free(model); return log; }
    L(log, @"ctx ok n_ctx=%u n_batch=%u (fresh KV)", llama_n_ctx(ctx), llama_n_ubatch(ctx));

    // 硬编码 prompt（不读模板）
    const char *prompt =
        "<|im_start|>user\n你好，请只用一句话介绍自己。<|im_end|>\n<|im_start|>assistant\n";
    L(log, @"===== PROMPT =====\n%@", [NSString stringWithUTF8String:prompt]);

    int32_t n = llama_tokenize(vocab, prompt, (int32_t)strlen(prompt), NULL, 0, true, true);
    if (n<0) n=-n;
    L(log, @"tokenize count=%d", n);
    std::vector<llama_token> toks(n);
    int32_t rn = llama_tokenize(vocab, prompt, (int32_t)strlen(prompt), toks.data(), n, true, true);
    if (rn<0) rn=-rn; if (rn>0 && rn<=n) toks.resize(rn);
    n=(int32_t)toks.size();
    { NSMutableString *ids=[NSMutableString string];
      for(int i=0;i<n;i++){ [ids appendFormat:@"%d ",toks[i]]; if((i+1)%16==0)[ids appendString:@"\n"]; }
      L(log, @"TOKEN IDS:\n%@", ids); }

    // 官方采样链：greedy（temp=0 等价 argmax），避免手写 argmax 与采样器行为不一致
    struct llama_sampler_chain_params sp = llama_sampler_chain_default_params();
    struct llama_sampler *smpl = llama_sampler_chain_init(sp);
    llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    L(log, @"sampler = greedy chain (official)");

    // prompt decode：官方 batch helper（pos 自动跟踪）
    struct llama_batch b1 = llama_batch_get_one(toks.data(), n);
    int32_t d1 = llama_decode(ctx, b1);
    L(log, @"llama_decode(prompt n=%d) = %d", n, d1);
    if (d1<0) { L(log,@"ERROR: prompt decode failed"); llama_sampler_free(smpl); llama_free(ctx); llama_model_free(model); return log; }

    std::vector<llama_token> gen;
    NSString *stop = @"max_tokens";
    for (int i=0;i<MAXTOK;i++) {
        llama_token id = llama_sampler_sample(smpl, ctx, -1);
        if (i<30) {
            char pb[128]={0}; int pn=llama_token_to_piece(vocab,id,pb,sizeof(pb),0,true);
            NSString *t = pn>0?[[NSString alloc] initWithBytes:pb length:pn encoding:NSUTF8StringEncoding]:@"";
            if (t.length>16) t=[t substringToIndex:16];
            L(log, @"out[%d] id=%d text=%@ eos=%d", i, id, t, llama_vocab_is_eog(vocab,id));
        }
        if (llama_vocab_is_eog(vocab,id)) { stop=@"eos"; break; }
        gen.push_back(id);
        llama_token one = id;
        struct llama_batch b2 = llama_batch_get_one(&one, 1);
        int32_t d2 = llama_decode(ctx, b2);
        if (i<3) L(log, @"llama_decode(gen i=%d)=%d", i, d2);
        if (d2<0) { stop=@"decode_failed"; break; }
    }
    L(log, @"STOP REASON=%@", stop);

    if (!gen.empty()) {
        std::vector<char> ob(gen.size()*8+256,0);
        int32_t dn = llama_detokenize(vocab, gen.data(), (int32_t)gen.size(), ob.data(), (int32_t)ob.size(), true, true);
        _lastOutput = dn>0?[[NSString alloc] initWithBytes:ob.data() length:dn encoding:NSUTF8StringEncoding]:@"";
        L(log, @"generated=%d", (int)gen.size());
        L(log, @"===== FINAL OUTPUT =====\n%@", _lastOutput);
    }
    llama_sampler_free(smpl);
    llama_free(ctx); llama_model_free(model);
    L(log, @"released model+context");
    [log appendString:@"========== v2 MINIMAL TEST END ==========\n"];
    return log;
}
@end
