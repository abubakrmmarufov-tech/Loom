import XCTest
import Loom3D
import LoomGLTF

extension GLTFImportTests {
    func testPlaybackAtAndAfterStep() throws {
        let linearKey = Float(31) / 30
        let stepKey = linearKey.nextUp
        var w = triangleWriter()
        let moveTimes = w.floats([0, linearKey, 3], type: "SCALAR")
        let positions = w.floats([0, 0, 0, 1, 0, 0, 2, 0, 0], type: "VEC3")
        let scaleTimes = w.floats([0, stepKey], type: "SCALAR")
        let scales = w.floats([1, 1, 1, 3, 3, 3], type: "VEC3")
        w.animations = [[
            "samplers": [
                ["input": moveTimes, "output": positions, "interpolation": "LINEAR"],
                ["input": scaleTimes, "output": scales, "interpolation": "STEP"],
            ],
            "channels": [
                ["sampler": 0, "target": ["node": 0, "path": "translation"]],
                ["sampler": 1, "target": ["node": 0, "path": "scale"]],
            ],
        ]]
        let payload = try GLTFImporter.payload(from: w.glb())
        let asset = try Model3DAsset(id: "step", payload: payload)
        let track = try XCTUnwrap(asset.clips.first?.tracks.first)
        for time: Float in [1.033, stepKey, 1.04, 2, 3] {
            let pose = AnimationPlayer3D.sampleTrack(track, at: time, bindT: .zero, bindR: F4(0, 0, 0, 1), bindS: F3(repeating: 1))
            print("time", time, "scale", pose.2.x)
            XCTAssertEqual(pose.2.x, time < stepKey ? 1 : 3, accuracy: 1e-5)
        }
    }
}
