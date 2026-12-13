{
  id = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M";
  backend = "gguf";
  target = {
    repo = "unsloth/Qwen4-35B-A3B-GGUF";
    revision = "3260a77d6f04ad2a5b227b1915b6a1d148140fad";
    subdir = "UD-Q4_K_M";
    projector = "mmproj-BF16.gguf";
    files = {
      # Splash reads config, tokenizer and chat template from the first shard.
      "UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf" = {
        bytes = 23664328800;
        sha256 = "d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433";
      };
      # The second shard is the IQ4_NL n-gram embedding table.
      "UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf" = {
        bytes = 11520258240;
        sha256 = "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4";
      };
      "mmproj-BF16.gguf" = {
        bytes = 902822144;
        sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
      };
    };
  };
  draft = {
    repo = "incoai/Qwen4-35B-A3B-DFlash2";
    revision = "c5a9152602aa9af9165e518f1df3aa09688217fe";
    subdir = ".";
    files = {
      "config.json" = {
        bytes = 2072;
        sha256 = "62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f";
      };
      # Splash quantizes the draft projections from BF16 at load time.
      "model.safetensors" = {
        bytes = 790326328;
        sha256 = "9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1";
      };
    };
  };
}
