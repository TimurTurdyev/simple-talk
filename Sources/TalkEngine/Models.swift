#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import TalkCore

/// Файл модели: путь в папке моделей, размер, SHA-256 и первоисточник.
public struct ModelFile: Sendable, Equatable {
    public var path: String
    public var size: Int64
    public var sha256: String
    public var origin: URL
    /// Адрес на своём сервере, если файл лежит не в папке моделей Simple Talk.
    public var mirror: URL?

    /// Программа со своего сервера: первоисточника в том же виде нет, это своя сборка.
    static func tool(_ name: String, _ size: Int64, _ sha256: String) -> ModelFile {
        own("tools/" + name, size, sha256)
    }

    /// Файл только со своего сервера: своя сборка или своя выгрузка модели.
    static func own(_ path: String, _ size: Int64, _ sha256: String) -> ModelFile {
        ModelFile(path, size, sha256, Models.mirror.appendingPathComponent(path).absoluteString)
    }

    init(_ path: String, _ size: Int64, _ sha256: String, _ origin: String, mirror: String? = nil) {
        self.path = path
        self.size = size
        self.sha256 = sha256
        self.origin = URL(string: origin)!
        self.mirror = mirror.flatMap(URL.init(string:))
    }
}

/// Модели, которые приложение качает само: сначала с первоисточника, при неудаче - со своего сервера.
/// Каждый файл сверяется по SHA-256, недокачанное докачивается с места обрыва.
/// Помощник и Whisper - в optional, их качают, только когда их выбрали.
public enum Models {
    public static let mirror = URL(string: "https://simple-talk.ru/dl/simple-talk/models/")!

    public static let core: [ModelFile] = common + diarization

    /// Разбивка по голосам: на Маке через MLX, на Windows та же модель в исходных весах для Transformers.
    #if os(macOS)
    static let diarization: [ModelFile] = [
        ModelFile("huggingface/mlx-community/Nemotron-3-Diarization-8bit/config.json", 1694, "3bf7cf46b3d889ceac701c59d4821bbc64926a1d86bd875f3b2b532de8f2da95",
                  "https://huggingface.co/mlx-community/Nemotron-3-Diarization-8bit/resolve/dd8b8ce3d69a80540a7e50150e2beed1c34fee37/config.json"),
        ModelFile("huggingface/mlx-community/Nemotron-3-Diarization-8bit/model.safetensors", 106613900, "8b09366e0e4f52370065c88b1d0d5b9a4fa73f686d989495418a2c5cfe39ab07",
                  "https://huggingface.co/mlx-community/Nemotron-3-Diarization-8bit/resolve/dd8b8ce3d69a80540a7e50150e2beed1c34fee37/model.safetensors"),
    ]
    #else
    static let diarization: [ModelFile] = [
        ModelFile("huggingface/nvidia/Nemotron-3-Diarization/config.json", 1458, "dd795ec07ffa09acf18d231aa3fa8642aa5c521760953754e02559a7413b6873",
                  "https://huggingface.co/nvidia/Nemotron-3-Diarization/resolve/f667ed73aee57d40cc39428eb768b4fd87a0a29e/config.json"),
        ModelFile("huggingface/nvidia/Nemotron-3-Diarization/model.safetensors", 396954592, "c074d86335b3b794f8fa5edc25594558f128bdb3914d27806a3a5a2e44963cb6",
                  "https://huggingface.co/nvidia/Nemotron-3-Diarization/resolve/f667ed73aee57d40cc39428eb768b4fd87a0a29e/model.safetensors"),
        ModelFile("huggingface/nvidia/Nemotron-3-Diarization/processor_config.json", 623, "91726746788a024a2f0f2f699a6c3667f0d74e6a0e9288fc44fe3018e23af68e",
                  "https://huggingface.co/nvidia/Nemotron-3-Diarization/resolve/f667ed73aee57d40cc39428eb768b4fd87a0a29e/processor_config.json"),
    ]
    #endif

    /// Модели движка (ONNX Runtime): выгрузки tools/export лежат только на своём сервере, Silero - с GitHub. Распознавание - в 8 битах:
    /// на замерах ошибок столько же, а памяти и времени вдвое меньше.
    public static let native: [ModelFile] = [
        ModelFile.own("onnx/gigaam/v3_e2e_rnnt/encoder.int8.onnx", 319200791, "dbea5c6158413e34b3707b99b65ec394c63cbd32da4164311f86dd65f86563d6"),
        ModelFile.own("onnx/gigaam/v3_e2e_rnnt/decoder.onnx", 4599971, "36d43da50f26430e36d7888739d34952397fe96a4c67f60bbbbb4335440c947b"),
        ModelFile.own("onnx/gigaam/v3_e2e_rnnt/joint.onnx", 2712927, "c185c3b56331f36022fee6afe7af3a3f2129fdfbb59ba859ea58c5302721c807"),
        ModelFile.own("onnx/gigaam/v3_e2e_rnnt/vocab.json", 12406, "260c932355adc98a7440d49887f72a2fca42256971ad07a4e91265e93859ff69"),
        ModelFile.own("onnx/gigaam/v3_e2e_rnnt/config.json", 218, "69a9ac067e880361f407725acbe2190497061bb97e6ab66f85139c3634f78427"),
        ModelFile.own("onnx/gigaam/v3_rnnt/encoder.int8.onnx", 319200791, "c6e290250f0747c76a54549b9c8aabc0734ed07203062d87361b912ce36764ab"),
        ModelFile.own("onnx/gigaam/v3_rnnt/decoder.onnx", 3331490, "51c74649bc17bea89df30093d55aafafc508329ead6919ba25cbb949336e6a95"),
        ModelFile.own("onnx/gigaam/v3_rnnt/joint.onnx", 1440479, "2f7c98a134cabbf8a91c3cf4895116f6a489e6909e5a38cea356bdc2935467f7"),
        ModelFile.own("onnx/gigaam/v3_rnnt/vocab.json", 197, "fcdd22214febeb4b910d7f91bd43de2601f1d924cdce6a82befe74011cddeb51"),
        ModelFile.own("onnx/gigaam/v3_rnnt/config.json", 217, "4fad3beec33d4cd8204f46f647becd7df5be727abfc11e3863b392a1081a8b7a"),
        ModelFile("onnx/silero-6.3/silero_vad.onnx", 2204103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
                  "https://raw.githubusercontent.com/snakers4/silero-vad/v6.3/src/silero_vad/data/silero_vad.onnx"),
        ModelFile.own("onnx/diarization/embed.onnx", 2157337, "5f3ac8660d85c132bb3a0c87c98ae85e9ecb549d791b085308f4c345d5cc938d"),
        ModelFile.own("onnx/diarization/core.onnx", 399638545, "81fa4d4b566e7f9a75eb2904248c9a0cd4a88cfca856b0d1575743165cac9a7f"),
        ModelFile.own("onnx/diarization/config.json", 394, "560b86bed9d6b45610007772df8bce9ed690a93dcf6f5bf34494309052c8fdc4"),
        ModelFile.own("onnx/diarization/silence.json", 6336, "c92195f96ac656b20c01b0f6f1d4320a2803199691aa19a14a8663b7bed37f2f"),
        ModelFile.own("onnx/e5/model.onnx", 471469670, "e58380baebebd73b74465f2211a49395ee5443d94e77dbf7a68d90b96b76807e"),
        ModelFile.own("onnx/e5/tokenizer.json", 17082730, "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39"),
    ] + common.filter { $0.path.hasPrefix("speaker/") }

    /// Модели по выбору: помощник и запасное распознавание. Качаются, когда их включают, тем же путём, что основные:
    /// сначала свой сервер, потом Hugging Face.
    public static let optional: [String: [ModelFile]] = [
        "mlx-community/Qwen3-14B-4bit": hf("mlx-community/Qwen3-14B-4bit", "a4d9b2df59d2c150bef02fcbe0d91046b7ca33a4", [
            ("added_tokens.json", 707, "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            ("config.json", 939, "a54ec18ffe24f3c909e9556471dc156ed9b3b61b872008831c7cba9d4768b4a5"),
            ("merges.txt", 1671853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ("model-00001-of-00002.safetensors", 5354381380, "5795efcfc7c96fd273e600562e8b111bfcc427415de9001d0a07e70cd99cff19"),
            ("model-00002-of-00002.safetensors", 2953517134, "2814562d654fe2d541fd4682804a0ccaa400e79701872c8e9f5998cf9481fdf8"),
            ("model.safetensors.index.json", 86266, "eb522fa2269e4a958bf625765bccde4a0677895a09eed23cdd8d1760dfc0259c"),
            ("special_tokens_map.json", 613, "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            ("tokenizer.json", 11422654, "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            ("tokenizer_config.json", 9706, "253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
            ("vocab.json", 2776833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ]),
        "mlx-community/Qwen3-8B-4bit": hf("mlx-community/Qwen3-8B-4bit", "545dc4251c05440727734bcd94334791f6ab0192", [
            ("added_tokens.json", 707, "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            ("config.json", 939, "e5485285fd7e289e76e9cffa112f6dc2e3426519082f7db9b69041589f81a218"),
            ("merges.txt", 1671853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ("model.safetensors", 4607835174, "f2d29621aab300336ad645567ff38c42aac755513006ef4e8a579cf7ef5256d8"),
            ("model.safetensors.index.json", 64065, "3fb25463b4078b1fc27159daa605190029c2e965f533bf0b1b594f96cbfceb8a"),
            ("special_tokens_map.json", 613, "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            ("tokenizer.json", 11422654, "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            ("tokenizer_config.json", 9706, "253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
            ("vocab.json", 2776833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ]),
        "mlx-community/gemma-4-e4b-it-4bit": hf("mlx-community/gemma-4-e4b-it-4bit", "475b9088d29754a3379866cf5aeb6b41acd313c2", [
            ("chat_template.jinja", 17336, "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
            ("config.json", 6628, "780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
            ("generation_config.json", 208, "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
            ("model.safetensors", 5146800534, "932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff"),
            ("model.safetensors.index.json", 240961, "f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093"),
            ("processor_config.json", 1316, "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
            ("tokenizer_config.json", 2740, "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
            ("tokenizer.json", 32169626, "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
        ]),
        "mlx-community/Qwen3.6-27B-4bit": hf("mlx-community/Qwen3.6-27B-4bit", "c000ac2c2057d94be3fa931000c31723aac53282", [
            ("chat_template.jinja", 7764, "e84f32a23fdda27689f868aa4a1a5621f41133e51a48d7f3efcbea2839574259"),
            ("config.json", 4573, "ede24666ac51e6d5ab948a8a1e6c72fc6effd941ba3aabb6dd942eb517c78043"),
            ("configuration.json", 51, "2d4464e2ead06bc9bc718c781309ad1e7baded626d66e8dcdc8b469ba185faf0"),
            ("generation_config.json", 202, "e70c136c1b78ddc1fb0905bac8e733a4dc448d4f852a5dd75143fffc70be550e"),
            ("model-00001-of-00003.safetensors", 5343268752, "2689680915661f040c50c35244d08b336def279e509e1ca11873f8dd1b0e7ce0"),
            ("model-00002-of-00003.safetensors", 5354185100, "a46183727b2c5cd16613fd8395f5e9e7cc4ad679644558cc87c9406fe334463d"),
            ("model-00003-of-00003.safetensors", 5357087747, "ac23bf70b1f239a040921d6f93770d74176fd435dbf44e42317053d06c68d702"),
            ("model.safetensors.index.json", 218281, "13b840162b4cb35c66fef7df072f7dbb4717908204364f5e5d9f9655a2758fa8"),
            ("preprocessor_config.json", 390, "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516"),
            ("processor_config.json", 1312, "51c5f33646392e0bf1ed3e96be02504da47406c21c6cb86925d8908d1a6c4da7"),
            ("tokenizer_config.json", 1139, "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
            ("tokenizer.json", 19989343, "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            ("video_preprocessor_config.json", 385, "7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13"),
            ("vocab.json", 6722759, "ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003"),
        ]),
        "unsloth/Qwen3-14B-GGUF": hf("unsloth/Qwen3-14B-GGUF", "a04a82c4739b3ef5fa6da7d10261db2c67dd1985", [
            ("Qwen3-14B-Q4_K_M.gguf", 9001753984, "5eaa0870bd81ed3b58a630a271234cfa604e43ffb3a19cd68e54a80dd9d52a66"),
        ]),
        "google/gemma-4-E4B-it-qat-q4_0-gguf": hf("google/gemma-4-E4B-it-qat-q4_0-gguf", "4b4a2c1d584be7264f87aac328a1bc739ce81b6c", [
            ("gemma-4-E4B_q4_0-it.gguf", 5154941280, "676c35070db6dbe52f93e9c864ee0fba4eddea94b9c875d9cb10daff453fbaee"),
        ]),
        "whisper": hf("mlx-community/whisper-large-v3-turbo", "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb", [
            ("config.json", 268, "b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379"),
            ("weights.safetensors", 1613977612, "951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6"),
        ]),
    ]

    /// Файлы модели по выбору (имя модели помощника или распознавания); пусто - модель не из списка.
    public static func files(for name: String) -> [ModelFile] { optional[name] ?? [] }

    /// Модели помощника вне Мака: GGUF для сервера, "точнее" и "быстрее".
    public static let ggufAccurate = "unsloth/Qwen3-14B-GGUF"
    public static let ggufFast = "google/gemma-4-E4B-it-qat-q4_0-gguf"

    /// Сборки сервера GGUF для Windows (scripts/build-gguf-server.sh): CUDA 12.4 с библиотеками, Vulkan, процессор.
    public static let ggufServers: [String: [ModelFile]] = [
        "cpu": [ModelFile.tool("gguf/gguf-server-win-cpu-x64.zip", 18072257, "b40ed60b185e18f1671b3c2a196d22d0d238338aa7e794fe0e23e8fdd942d492")],
        "vulkan": [ModelFile.tool("gguf/gguf-server-win-vulkan-x64.zip", 30910664, "4a9cf51b223ed97fd0870d26863053036405238f6e5d41a19ff8d2b7348ea4de")],
        "cuda": [ModelFile.tool("gguf/gguf-server-win-cuda-x64.zip", 667701213, "048e27062828dd4f9f01292258dea7d6fe40694374513b3b4a242697934723bb")],
    ]

    static func hf(_ repo: String, _ rev: String, _ files: [(String, Int64, String)]) -> [ModelFile] {
        files.map { ModelFile("huggingface/\(repo)/\($0.0)", $0.1, $0.2, "https://huggingface.co/\(repo)/resolve/\(rev)/\($0.0)") }
    }

    static let common: [ModelFile] = [
        ModelFile("huggingface/intfloat/multilingual-e5-small/1_Pooling/config.json", 200, "987f7a67a38fa564c849bb5d277c52ab9088a84368fc0be31a354125aebb12a0",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/1_Pooling/config.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/config.json", 655, "69137736cab8b8903a07fe8afaafdda25aac55415a12a55d1bffa9f581abf959",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/config.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/model.safetensors", 470641600, "1a55775f53449dac10a2bcbc312469fac40b96d53198c407081a831f81c98477",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/model.safetensors"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/modules.json", 387, "c6e29747481e8b5dd2b58401966aeac910de39092f90cda9a704b1545f902b04",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/modules.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/onnx/config.json", 653, "bbb7c1333fc4b3e27fbc9cd5d2070aabcc1d4dfb99917c3633e772f97545a6b6",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/config.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/onnx/sentencepiece.bpe.model", 5069051, "cfc8146abe2a0488e9e2a0c56de7952f7c11ab059eca145a0a727afce0db2865",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/sentencepiece.bpe.model"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/onnx/special_tokens_map.json", 167, "d05497f1da52c5e09554c0cd874037a083e1dc1b9cfd48034d1c717f1afc07a7",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/special_tokens_map.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/onnx/tokenizer.json", 17082730, "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/tokenizer.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/onnx/tokenizer_config.json", 443, "a1d6bc8734a6f635dc158508bef000f8e2e5a759c7d92f984b2c86e5ff53425b",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/tokenizer_config.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/sentence_bert_config.json", 57, "948201d8329907aae938fa62f9ceeed53f5694dacc2b87b9f3b78b37ee986529",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/sentence_bert_config.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/sentencepiece.bpe.model", 5069051, "cfc8146abe2a0488e9e2a0c56de7952f7c11ab059eca145a0a727afce0db2865",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/sentencepiece.bpe.model"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/special_tokens_map.json", 167, "d05497f1da52c5e09554c0cd874037a083e1dc1b9cfd48034d1c717f1afc07a7",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/special_tokens_map.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/tokenizer.json", 17082730, "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/tokenizer.json"),
        ModelFile("huggingface/intfloat/multilingual-e5-small/tokenizer_config.json", 443, "a1d6bc8734a6f635dc158508bef000f8e2e5a759c7d92f984b2c86e5ff53425b",
                  "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/tokenizer_config.json"),
        // У первоисточника (выпуск sherpa-onnx) файл теперь на байт длиннее: берем свою копию.
        ModelFile.own("speaker/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx", 39593761, "1a331345f04805badbb495c775a6ddffcdd1a732567d5ec8b3d5749e3c7a5e4b"),
        ModelFile("gigaam/v3_e2e_rnnt.ckpt", 448929252, "f60c62fe45902d967000770a12f260de7c5ac4d4b8e5e852f1df8c548e3958b5",
                  "https://cdn.chatwm.opensmodel.sberdevices.ru/GigaAM/v3_e2e_rnnt.ckpt"),
        ModelFile("gigaam/v3_e2e_rnnt_tokenizer.model", 255336, "828c12c991019eef952a960661f25a92d6ad279591e2ea466b4aeddf1d20a18a",
                  "https://cdn.chatwm.opensmodel.sberdevices.ru/GigaAM/v3_e2e_rnnt_tokenizer.model"),
        ModelFile("gigaam/v3_rnnt.ckpt", 446390032, "6b902433bfdc707c0995f3cb94f033bddc16bd5d0a1cf3bf0ff10d6b5e36ed12",
                  "https://cdn.chatwm.opensmodel.sberdevices.ru/GigaAM/v3_rnnt.ckpt"),
    ]

    /// Программы для звука и установщик компонентов: без них нет расшифровки, а ставить их через Терминал
    /// обычному человеку трудно. Только со своего сервера; собирает их scripts/build-tools.sh.
    static let allTools: [ModelFile] = [
        ModelFile.tool("arm64/ffmpeg", 3153808, "2215b8b1c8999494903dc365c2055addeb35e58ee5b8409ebde53d8e46f0a3ff"),
        ModelFile.tool("arm64/ffprobe", 2984400, "e2bd021a826e1bddcf7f3e0d21e6d2858561d73e4a3fc5c145bc38f8006a4100"),
        ModelFile.tool("arm64/uv", 43403808, "ee694042316fcb760b176ea8d3fb673790fd8d573ed06f28a4d52a01066c358d"),
        ModelFile.tool("x86_64/ffmpeg", 3358976, "a5293bd5fc93d6a5305a30e7d9561b698682d4354b6caef7de3e34ec98bbc7ac"),
        ModelFile.tool("x86_64/ffprobe", 3168112, "560d80a59a8be0f5339d6a126a9d32314b7e3993d241271ac9857f398865dec3"),
        ModelFile.tool("x86_64/uv", 48527700, "bcd31f7fa084e31bcad818bbaed9c41c0155f72c66ed257ce87772885d30a554"),
    ]

    /// Программы под процессор этого Мака. Собраны только для Мака: на Windows они в сборке, на Linux - из системы.
    public static var tools: [ModelFile] {
        #if os(macOS)
        let arch = Worker.appleSilicon ? "arm64" : "x86_64"
        return allTools.filter { $0.path.hasPrefix("tools/\(arch)/") }
        #else
        return []
        #endif
    }

    /// Куда кладутся скачанные программы; Exec ищет в ней после системных мест.
    public static var toolsDir: URL { dir.appendingPathComponent("tools/" + (Worker.appleSilicon ? "arm64" : "x86_64"), isDirectory: true) }

    /// Программы ставятся без Терминала: для этого Мака есть свои сборки.
    public static var canFetchTools: Bool { !tools.isEmpty }

    /// Программы, которых не хватает: ffmpeg и ffprobe, uv.
    public static func tools(for missing: [String]) -> [ModelFile] {
        tools.filter { f in missing.contains { f.path.hasSuffix("/" + $0) } }
    }

    static func makeExecutable(_ files: [ModelFile]) {
        for f in files { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url(f).path) }
    }

    public static var dir: URL { Paths.data.appendingPathComponent("models", isDirectory: true) }

    public static func url(_ f: ModelFile) -> URL { dir.appendingPathComponent(f.path) }

    /// Файлы, которых нет или которые недокачаны. Сумма проверяется при скачивании, здесь - только размер.
    public static func missing(_ files: [ModelFile] = core) -> [ModelFile] {
        files.filter { f in
            (try? FileManager.default.attributesOfItem(atPath: url(f).path)[.size] as? Int64) != f.size
        }
    }

    public static var bytesMissing: Int64 { missing().reduce(0) { $0 + $1.size } }

    /// "512 из 1500 МБ, 2.8 МБ/с": скорость видна, чтобы долгая загрузка не казалась зависшей.
    public static func progressText(_ done: Int64, _ total: Int64, since start: Date) -> String {
        let secs = Date().timeIntervalSince(start)
        let rate = secs > 2 ? String(format: ", %.1f МБ/с", Double(done) / secs / 1_000_000) : ""
        return "\(done >> 20) из \(total >> 20) МБ" + rate
    }

    /// Докачивает недостающее, по два файла сразу (больше сервер не даёт). progress - скачано байт из всего.
    public static func fetch(_ files: [ModelFile] = core, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        let todo = missing(files)
        guard !todo.isEmpty else { return }
        for f in todo { adopt(f) }
        let left = missing(files)
        let total = left.reduce(0) { $0 + $1.size }
        let done = Mutex<[String: Int64]>([:])
        let report: @Sendable (String, Int64) -> Void = { path, n in
            let sum = done.withLock { $0[path] = n; return $0.values.reduce(0, +) }
            progress?(sum, total)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var queue = left[...]
            for _ in 0..<min(2, queue.count) {
                let f = queue.removeFirst()
                group.addTask { try await download(f) { report(f.path, $0) } }
            }
            while try await group.next() != nil {
                if let f = queue.popFirst() { group.addTask { try await download(f) { report(f.path, $0) } } }
            }
        }
    }

    /// Модель уже лежит в кэше библиотек (скачана раньше): копия APFS вместо повторной загрузки.
    static func adopt(_ f: ModelFile) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        if f.path.hasPrefix("gigaam/") {
            candidates.append(home.appendingPathComponent(".cache/" + f.path))
        } else if f.path.hasPrefix("huggingface/") {
            let parts = f.path.dropFirst("huggingface/".count).split(separator: "/", maxSplits: 2).map(String.init)
            if parts.count == 3 {
                let snaps = home.appendingPathComponent(".cache/huggingface/hub/models--\(parts[0])--\(parts[1])/snapshots")
                for s in (try? FileManager.default.contentsOfDirectory(at: snaps, includingPropertiesForKeys: nil)) ?? [] {
                    candidates.append(s.appendingPathComponent(parts[2]).resolvingSymlinksInPath())
                }
            }
        }
        for c in candidates where (try? sha256(c)) == f.sha256 {
            let to = url(f)
            try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: to)
            if (try? FileManager.default.copyItem(at: c, to: to)) != nil { return }
        }
    }

    /// Один файл: первоисточник, при ошибке - свой сервер; кусками с Range, чтобы обрыв не начинал всё заново.
    static func download(_ f: ModelFile, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let to = url(f)
        let part = to.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        let copy = f.mirror ?? mirror.appendingPathComponent(f.path)
        let sources = copy == f.origin ? [f.origin] : [f.origin, copy]
        var lastError: Error = ModelError.failed(f.path)
        for src in sources {
            do {
                try await fetchRanges(src, into: part, size: f.size, progress: progress)
                guard try sha256(part) == f.sha256 else {
                    try? FileManager.default.removeItem(at: part)
                    throw ModelError.broken(f.path)
                }
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.moveItem(at: part, to: to)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                Log.error("модель \(f.path) с \(src.host() ?? "")", error)
            }
        }
        throw lastError
    }

    static let chunk: Int64 = 16 << 20

    private static func fetchRanges(_ src: URL, into part: URL, size: Int64,
                                    progress: @Sendable (Int64) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        let fh = try FileHandle(forWritingTo: part)
        defer { try? fh.close() }
        var have = Int64(try fh.seekToEnd())
        if have > size {
            try fh.truncate(atOffset: 0)
            have = 0
        }
        var busy = 0
        while have < size {
            try Task.checkCancellation()
            var req = URLRequest(url: src, timeoutInterval: 60)
            req.setValue("bytes=\(have)-\(min(have + chunk, size) - 1)", forHTTPHeaderField: "Range")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 503 || code == 429 {
                // Сервер даёт две загрузки сразу; третья ждёт и пробует снова.
                busy += 1
                guard busy < 20 else { throw ModelError.http(code) }
                try await Task.sleep(for: .seconds(3))
                continue
            }
            busy = 0
            if code == 200, have == 0, Int64(data.count) == size {
                try fh.write(contentsOf: data)
                have = size
            } else if code == 206, !data.isEmpty {
                try fh.write(contentsOf: data)
                have += Int64(data.count)
            } else {
                throw ModelError.http(code)
            }
            progress(have)
        }
    }

    static func sha256(_ file: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }
        var h = SHA256()
        while let d = try fh.read(upToCount: 8 << 20), !d.isEmpty { h.update(data: d) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum ModelError: LocalizedError {
    case failed(String)
    case broken(String)
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .failed: return "Не удалось скачать компоненты: проверьте интернет и попробуйте ещё раз."
        case .broken: return "Файл скачался с ошибкой. Попробуйте ещё раз: недокачанное продолжится с места обрыва."
        case .http(let c): return "Сервер загрузки сейчас недоступен (код \(c)). Попробуйте позже."
        }
    }
}
