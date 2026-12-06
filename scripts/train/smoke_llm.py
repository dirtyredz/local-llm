"""Unsloth QLoRA smoke: tooling check only, not a training run.

usage: python smoke_llm.py --check
       python smoke_llm.py --model <hf repo> --out <dir> [--steps 1]
Trains a LoRA adapter for --steps steps on a 20-example MADE-UP toy dataset (it tests that the stack
loads a 4-bit model, back-propagates and saves; the data teaches nothing) and prints one JSON line:
loss per step, peak VRAM, seconds.
"""
import argparse, faulthandler, json, sys, time


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--check", action="store_true")
    p.add_argument("--model", default="unsloth/Qwen3-1.7B-unsloth-bnb-4bit")
    p.add_argument("--out")
    p.add_argument("--steps", type=int, default=1)
    a = p.parse_args()

    t0 = time.time()
    import unsloth  # noqa: F401  (must be imported before transformers/trl/peft)
    import torch

    if a.check:
        import bitsandbytes, peft, transformers, trl, triton
        print(json.dumps(dict(unsloth=unsloth.__version__, torch=torch.__version__, cuda=torch.version.cuda,
                              gpu=torch.cuda.get_device_name(0), bitsandbytes=bitsandbytes.__version__, peft=peft.__version__,
                              transformers=transformers.__version__, trl=trl.__version__, triton=triton.__version__)))
        sys.exit(0 if torch.cuda.is_available() else 1)

    from datasets import Dataset
    from transformers import TrainerCallback
    from trl import SFTConfig, SFTTrainer
    from unsloth import FastLanguageModel

    topics = ["lamps", "kettles", "bicycles", "gardens", "clocks", "maps", "boats", "ladders", "pianos", "tents"]
    rows = [{"text": f"Question: Tell me one fact about {t}.\nAnswer: Toy fact number {i} about {t}: they are made-up smoke-test data."}
            for i, t in enumerate(topics * 2)]  # 20 toy examples

    model, tok = FastLanguageModel.from_pretrained(a.model, max_seq_length=512, load_in_4bit=True)
    model = FastLanguageModel.get_peft_model(model, r=16, lora_alpha=16, lora_dropout=0,
                                             target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
                                             use_gradient_checkpointing="unsloth", random_state=0)
    losses = []

    class Losses(TrainerCallback):
        def on_log(self, args, state, control, logs=None, **kw):
            if logs and "loss" in logs: losses.append(round(float(logs["loss"]), 4))

    torch.cuda.reset_peak_memory_stats()
    t1 = time.time()
    trainer = SFTTrainer(model=model, processing_class=tok, train_dataset=Dataset.from_list(rows), callbacks=[Losses()],
                         args=SFTConfig(output_dir=a.out, dataset_text_field="text", max_seq_length=512, per_device_train_batch_size=2,
                                        gradient_accumulation_steps=1, max_steps=a.steps, learning_rate=2e-4, logging_steps=1,
                                        optim="adamw_8bit", report_to="none", save_strategy="no", seed=0, dataset_num_proc=1))
    trainer.train()
    train_s = time.time() - t1
    model.save_pretrained(a.out); tok.save_pretrained(a.out)
    print(json.dumps(dict(model=a.model, steps=a.steps, losses=losses, peak_vram_gib=round(torch.cuda.max_memory_reserved() / 2**30, 2),
                          train_seconds=round(train_s, 1), total_seconds=round(time.time() - t0, 1), adapter=a.out)))


if __name__ == "__main__":  # worker processes re-import this module on Windows (spawn)
    faulthandler.enable()
    main()
