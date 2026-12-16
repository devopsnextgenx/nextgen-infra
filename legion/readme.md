# Model download command

### Qwen3.6

```bash
hf download unsloth/Qwen3.6-35B-A3B-GGUF \
  --include "Qwen3.6-35B-A3B-UD-Q3_K_M.gguf" \
  --include "mmproj-F16.gguf" \
  --local-dir /home/shared/common/llama.cpp/models/models--unsloth--Qwen3.6-35B-A3B-GGUF

hf download HauhauCS/Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive \
  --include "Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive-Q4_K_M.gguf" \
  --include "mmproj-Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive-f16.gguf" \
  --local-dir /home/shared/common/llama.cpp/models/models--hauhaucs--Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive
```
### Qwen4

```bash
hf download unsloth/Qwen4-35B-A3B-GGUF \
  --include "UD-Q3_K_XL/*" \
  --include "mmproj-F16.gguf" \
  --local-dir /home/shared/common/llama.cpp/models/models--unsloth--Qwen4-35B-A3B-GGUF

hf download unsloth/Qwen4-35B-A3B-GGUF \
  --include "UD-IQ4_XS/*" \
  --include "mmproj-F16.gguf" \
  --local-dir /home/shared/common/llama.cpp/models/models--unsloth--Qwen4-35B-A3B-GGUF
```

### Qwen4 abliterated

```bash
hf download ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF \
  --include "*IQ3_S*" \
  --local-dir /home/shared/common/llama.cpp/models/qwen4-35b-a3b-gsq-rco

hf download ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf \
  --local-dir /home/shared/common/llama.cpp/models/qwen4-35b-a3b-gsq-rco

hf download huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF \
  --include "*IQ4_XS*" \
  --local-dir /home/shared/common/llama.cpp/models/huihui-qwen4-35b-a3b-abliterated
```

### Gemma4 NSFW

```bash
hf download Jommarn/UNSEEN_Gemma_4_26B_NSFW-GGUF \
  --include "UNSEEN_Gemma_4_26B_NSFW_Q4_K_M.gguf" \
  --include "mmproj-gemma4-vision-f16.gguf" \
  --local-dir /home/shared/common/llama.cpp/models/models--Jommarn--UNSEEN_Gemma_4_26B_NSFW-GGUF

```