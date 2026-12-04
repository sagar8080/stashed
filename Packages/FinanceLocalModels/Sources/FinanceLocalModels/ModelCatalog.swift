import Foundation

/// Models Stashed has tried, each pinned to one Hugging Face commit with every file's SHA-256.
/// A changed file on the server fails the hash check and is never installed.
public enum ModelCatalog {
    /// Smallest first. All fit within the memory guard on a 24 GB Mac.
    public static let models: [LocalModel] = [qwen3_4b, qwen3_8b, gemma4_e4b]

    public static let qwen3_4b = LocalModel(
        id: "qwen3-4b-instruct-2507-4bit-50d4277",
        name: "Qwen3 4B Instruct",
        source: .huggingFace(repository: "mlx-community/Qwen3-4B-Instruct-2507-4bit", commit: "50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b"),
        files: [
            ModelFile(name: "added_tokens.json", size: 707, sha256: "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            ModelFile(name: "chat_template.jinja", size: 4040, sha256: "40c21f34cf67d8c760ef72f8ad3ae5afad514299d4b06e91dd9a8d705af7b541"),
            ModelFile(name: "config.json", size: 938, sha256: "574349e5a343236546fda55e4744a76e181f534182d7dc60ff1bad7e7a502849"),
            ModelFile(name: "generation_config.json", size: 238, sha256: "835fffe355c9438e7a25be099b3fccaa98350b83451f9fd2d99512e74f1ade48"),
            ModelFile(name: "merges.txt", size: 1671853, sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ModelFile(name: "model.safetensors", size: 2263022417, sha256: "2a73c6c248601ab904e035548abd8e6abb65ea27dcb5f342fb0a8910eb44173f"),
            ModelFile(name: "model.safetensors.index.json", size: 63964, sha256: "388d811b8b7c2608dd04cce1bcb04a8bf715d19b42790894e6d3427ff429a777"),
            ModelFile(name: "special_tokens_map.json", size: 613, sha256: "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            ModelFile(name: "tokenizer.json", size: 11422654, sha256: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            ModelFile(name: "tokenizer_config.json", size: 5440, sha256: "4397cc477eb6d79715ccd2000accd6b3531928f30029665832fa1b255f24d2b9"),
            ModelFile(name: "vocab.json", size: 2776833, sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ],
        licence: "Apache 2.0",
        extraEOSTokens: ["<|im_end|>"],
        isTested: true,
        summary: "Fast and small, a good first choice. On Stashed’s test merchants it placed 39 of 43 in about 17 seconds.")

    public static let qwen3_8b = LocalModel(
        id: "qwen3-8b-4bit-545dc42",
        name: "Qwen3 8B",
        source: .huggingFace(repository: "mlx-community/Qwen3-8B-4bit", commit: "545dc4251c05440727734bcd94334791f6ab0192"),
        files: [
            ModelFile(name: "added_tokens.json", size: 707, sha256: "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            ModelFile(name: "config.json", size: 939, sha256: "e5485285fd7e289e76e9cffa112f6dc2e3426519082f7db9b69041589f81a218"),
            ModelFile(name: "merges.txt", size: 1671853, sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ModelFile(name: "model.safetensors", size: 4607835174, sha256: "f2d29621aab300336ad645567ff38c42aac755513006ef4e8a579cf7ef5256d8"),
            ModelFile(name: "model.safetensors.index.json", size: 64065, sha256: "3fb25463b4078b1fc27159daa605190029c2e965f533bf0b1b594f96cbfceb8a"),
            ModelFile(name: "special_tokens_map.json", size: 613, sha256: "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            ModelFile(name: "tokenizer.json", size: 11422654, sha256: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            ModelFile(name: "tokenizer_config.json", size: 9706, sha256: "253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
            ModelFile(name: "vocab.json", size: 2776833, sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ],
        licence: "Apache 2.0",
        extraEOSTokens: ["<|im_end|>"],
        isTested: true,
        summary: "The most accurate in testing, 42 of 43, and about three times slower than Qwen3 4B.")

    public static let gemma4_e4b = LocalModel(
        id: "gemma-4-e4b-it-4bit-475b908",
        name: "Gemma 4 E4B",
        source: .huggingFace(repository: "mlx-community/gemma-4-e4b-it-4bit", commit: "475b9088d29754a3379866cf5aeb6b41acd313c2"),
        files: [
            ModelFile(name: "chat_template.jinja", size: 17336, sha256: "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
            ModelFile(name: "config.json", size: 6628, sha256: "780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
            ModelFile(name: "generation_config.json", size: 208, sha256: "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
            ModelFile(name: "model.safetensors", size: 5146800534, sha256: "932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff"),
            ModelFile(name: "model.safetensors.index.json", size: 240961, sha256: "f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093"),
            ModelFile(name: "processor_config.json", size: 1316, sha256: "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
            ModelFile(name: "tokenizer.json", size: 32169626, sha256: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
            ModelFile(name: "tokenizer_config.json", size: 2740, sha256: "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
        ],
        licence: "Gemma terms of use",
        extraEOSTokens: ["<turn|>"],
        isTested: true,
        summary: "Google’s small model. The most cautious in testing: it never guessed a made-up merchant, and placed 36 of 43.")
}
