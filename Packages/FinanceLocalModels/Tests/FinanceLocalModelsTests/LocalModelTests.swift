import Foundation
import Testing
@testable import FinanceLocalModels

@Suite struct ModelPolicyTests {
    @Test func namesCannotLeaveTheModelFolder() {
        for name in ["model.safetensors", "config.json", "chat_template.jinja", "merges.txt", "model-00001-of-00002.safetensors"] {
            #expect(ModelFilePolicy.isAllowed(name), "\(name)")
        }
        for name in ["../ledger.sqlite", "sub/config.json", ".hidden.json", "", "model..safetensors", "naïve.json",
                     String(repeating: "a", count: 129) + ".json"] {
            #expect(!ModelFilePolicy.isSafeName(name), "\(name)")
        }
    }

    @Test func onlyWeightsAndConfigurationAreAllowed() {
        for name in ["pytorch_model.bin", "model.pt", "weights.pkl", "modeling_qwen.py", "tokenizer.model", "run.sh", "model.gguf"] {
            #expect(!ModelFilePolicy.isAllowed(name), "\(name)")
        }
    }

    @Test func weightsMustFitInHalfTheMemory() throws {
        let gib: UInt64 = 1 << 30
        #expect(ModelFilePolicy.maximumWeights(physicalMemory: 24 * gib) == Int64(12 * gib))
        let big = model(weights: Int64(13 * gib))
        #expect(throws: LocalModelError.tooLarge(weights: Int64(13 * gib), allowed: Int64(12 * gib))) {
            try ModelFilePolicy.check(big, physicalMemory: 24 * gib)
        }
        try ModelFilePolicy.check(model(weights: Int64(5 * gib)), physicalMemory: 24 * gib)
    }

    @Test func aModelNeedsWeightsAndATokenizer() {
        let noWeights = LocalModel(id: "x", name: "X", source: .folder(name: "X"),
                                   files: [file("config.json"), file("tokenizer.json"), file("tokenizer_config.json")],
                                   licence: "", isTested: false)
        #expect(throws: LocalModelError.incomplete(missing: ["safetensors weights"])) { try ModelFilePolicy.check(noWeights) }
        let noTokenizer = LocalModel(id: "x", name: "X", source: .folder(name: "X"),
                                     files: [file("config.json"), file("model.safetensors", size: 10)], licence: "", isTested: false)
        #expect(throws: LocalModelError.incomplete(missing: ["tokenizer.json", "tokenizer_config.json"])) { try ModelFilePolicy.check(noTokenizer) }
    }

    @Test func catalogModelsArePinnedAndFitA24GBMac() throws {
        let gib: UInt64 = 1 << 30
        #expect(Set(ModelCatalog.models.map(\.id)).count == ModelCatalog.models.count)
        for model in ModelCatalog.models {
            try ModelFilePolicy.check(model, physicalMemory: 24 * gib)
            guard case .huggingFace(let repository, let commit) = model.source else {
                Issue.record("\(model.name) isn't pinned to a commit"); continue
            }
            #expect(commit.count == 40 && commit.allSatisfy(\.isHexDigit), "\(model.name)")
            #expect(model.id == ModelFilePolicy.modelID(repository: repository, commit: commit))
            #expect(model.isTested && !model.extraEOSTokens.isEmpty && !model.licence.isEmpty)
            for file in model.files {
                #expect(model.downloadURL(for: file)?.absoluteString.hasPrefix("https://huggingface.co/\(repository)/resolve/\(commit)/") == true)
            }
        }
    }
}

@Suite struct HuggingFaceListingTests {
    @Test func listsOnlyAllowedFilesAtTheResolvedCommit() throws {
        let json = """
        {"sha": "545DC4251C05440727734BCD94334791F6AB0192", "cardData": {"license": "apache-2.0"},
         "siblings": [
          {"rfilename": ".gitattributes", "size": 1570},
          {"rfilename": "README.md", "size": 857},
          {"rfilename": "config.json", "size": 939},
          {"rfilename": "model.safetensors", "size": 4607835174,
           "lfs": {"sha256": "f2d29621aab300336ad645567ff38c42aac755513006ef4e8a579cf7ef5256d8"}},
          {"rfilename": "pytorch_model.bin", "size": 99, "lfs": {"sha256": "00"}},
          {"rfilename": "modeling_evil.py", "size": 10},
          {"rfilename": "onnx/model.json", "size": 10},
          {"rfilename": "tokenizer.json", "size": 11422654}
         ]}
        """
        let listing = try HuggingFaceListing(repository: "mlx-community/Qwen3-8B-4bit", json: Data(json.utf8))
        #expect(listing.commit == "545dc4251c05440727734bcd94334791f6ab0192")
        #expect(listing.licence == "apache-2.0")
        #expect(listing.files.map(\.name) == ["config.json", "model.safetensors", "tokenizer.json"])
        #expect(listing.files.first { $0.name == "model.safetensors" }?.sha256 == "f2d29621aab300336ad645567ff38c42aac755513006ef4e8a579cf7ef5256d8")
        #expect(listing.files.first { $0.name == "config.json" }?.sha256 == nil)
        #expect(listing.skipped == ["modeling_evil.py", "onnx/model.json", "pytorch_model.bin"])
        #expect(listing.url(for: listing.files[1])?.absoluteString ==
                "https://huggingface.co/mlx-community/Qwen3-8B-4bit/resolve/545dc4251c05440727734bcd94334791f6ab0192/model.safetensors")
    }

    @Test func refusesWhatIsNotARepositoryOrRevision() {
        #expect(throws: LocalModelError.self) { try HuggingFaceListing.apiURL(repository: "../../etc", revision: "main") }
        #expect(throws: LocalModelError.self) { try HuggingFaceListing.apiURL(repository: "https://evil.example/x", revision: "main") }
        #expect(throws: LocalModelError.self) { try HuggingFaceListing.apiURL(repository: "a/b", revision: "main?x=1") }
        #expect(throws: LocalModelError.unreadableListing) { try HuggingFaceListing(repository: "a/b", json: Data("{}".utf8)) }
        #expect((try? HuggingFaceListing.apiURL(repository: "mlx-community/Qwen3-4B-4bit", revision: ""))?.absoluteString ==
                "https://huggingface.co/api/models/mlx-community/Qwen3-4B-4bit/revision/main?blobs=true")
    }
}

@Suite struct ModelFilesTests {
    @Test func copiesOnlyWhatMatchesItsHash() throws {
        let folder = try temporaryFolder()
        let source = folder.appendingPathComponent("source.json")
        try Data(#"{"a": 1}"#.utf8).write(to: source)
        let hash = try ModelFiles.sha256(of: source)
        let destination = folder.appendingPathComponent("config.json")

        let copied = try ModelFiles.copy(from: FileHandle(forReadingFrom: source), to: destination, size: 8, sha256: hash)
        #expect(copied == hash && FileManager.default.fileExists(atPath: destination.path))
        let permissions = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        #expect(permissions == 0o400)

        let other = folder.appendingPathComponent("other.json")
        #expect(throws: LocalModelError.hashMismatch("other.json")) {
            try ModelFiles.copy(from: FileHandle(forReadingFrom: source), to: other, size: 8, sha256: String(repeating: "0", count: 64))
        }
        #expect(throws: LocalModelError.sizeMismatch("other.json")) {
            try ModelFiles.copy(from: FileHandle(forReadingFrom: source), to: other, size: 7, sha256: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: other.path) && !FileManager.default.fileExists(atPath: other.path + ".partial"))
    }

    @Test func verifyRefusesChangedMissingOrExtraFiles() throws {
        let folder = try temporaryFolder()
        let bytes = Data("weights".utf8)
        try bytes.write(to: folder.appendingPathComponent("model.safetensors"))
        let hash = try ModelFiles.sha256(of: folder.appendingPathComponent("model.safetensors"))
        let model = LocalModel(id: "m", name: "M", source: .folder(name: "M"),
                               files: [ModelFile(name: "model.safetensors", size: Int64(bytes.count), sha256: hash)],
                               licence: "", isTested: false)
        try ModelFiles.verify(model, in: folder)

        try Data("extra".utf8).write(to: folder.appendingPathComponent("planted.safetensors"))
        #expect(throws: LocalModelError.unexpectedFile("planted.safetensors")) { try ModelFiles.verify(model, in: folder) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("planted.safetensors"))

        try Data("wEights".utf8).write(to: folder.appendingPathComponent("model.safetensors"))
        #expect(throws: LocalModelError.hashMismatch("model.safetensors")) { try ModelFiles.verify(model, in: folder) }

        try FileManager.default.removeItem(at: folder.appendingPathComponent("model.safetensors"))
        #expect(throws: LocalModelError.missingFile("model.safetensors")) { try ModelFiles.verify(model, in: folder) }
    }
}

private func file(_ name: String, size: Int64 = 1) -> ModelFile {
    ModelFile(name: name, size: size, sha256: String(repeating: "a", count: 64))
}

private func model(weights: Int64) -> LocalModel {
    LocalModel(id: "m", name: "M", source: .folder(name: "M"),
               files: [file("config.json"), file("tokenizer.json"), file("tokenizer_config.json"), file("model.safetensors", size: weights)],
               licence: "", isTested: false)
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("FinanceLocalModelsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
