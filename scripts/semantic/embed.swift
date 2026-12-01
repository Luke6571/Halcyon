// Embeds CLIP token ids with the MobileCLIP-S2 text model and L2-normalises.
// usage: embed <text.mlpackage> <tokens.json> <out.json>
// tokens.json: {text: [77 ints]}  ->  out.json: {text: [512 floats]}
import CoreML
import Foundation

func norm(_ v: [Float]) -> [Float] {
    let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
    return v.map { $0 / n }
}

let args = CommandLine.arguments
guard args.count == 4 else {
    FileHandle.standardError.write(Data("usage: embed <text.mlpackage> <tokens.json> <out.json>\n".utf8))
    exit(2)
}
let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
let model = try MLModel(contentsOf: compiled)
let toks = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [String: [Int]]
var result: [String: [Float]] = [:]
for (text, ids) in toks {
    precondition(ids.count == 77, "token list must have 77 ids")
    let a = try MLMultiArray(shape: [1, 77], dataType: .int32)
    for (i, v) in ids.enumerated() { a[i] = NSNumber(value: v) }
    let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["text": a]))
    let m = out.featureValue(for: "final_emb_1")!.multiArrayValue!
    result[text] = norm((0..<m.count).map { m[$0].floatValue })
}
try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: args[3]))
