import Testing
@testable import RetoucheCore

@Suite("Devices")
struct DeviceScreenTests {
    @Test("Pixels per point of iPhones and iPads, either way up", arguments: [
        (1206, 2622, 3.0), (2796, 1290, 3), (1080, 2340, 3), (828, 1792, 2), (750, 1334, 2), (1640, 2360, 2), (2064, 2752, 2),
    ])
    func iOS(width: Int, height: Int, scale: Double) {
        #expect(DeviceScreen.iOSScale(width: width, height: height) == scale)
    }

    @Test("Android devices that are ready, their density and their app in front")
    func android() {
        let devices = DeviceScreen.androidDevices("""
            List of devices attached
            1A2B3C         device usb:1-1 product:panther model:Pixel_7 device:panther transport_id:1
            XYZ            unauthorized usb:1-2 transport_id:2
            emulator-5554  device

            """)
        #expect(devices.map(\.serial) == ["1A2B3C", "emulator-5554"])
        #expect(devices.map(\.model) == ["Pixel 7", "Android device"])
        #expect(DeviceScreen.androidScale("Physical density: 420\n") == 2.63)
        #expect(DeviceScreen.androidScale("Physical density: 420\nOverride density: 480\n") == 3)
        #expect(DeviceScreen.androidScale("error") == nil)
        #expect(DeviceScreen.androidApp("  topResumedActivity=ActivityRecord{1a2b u0 com.example.my_app/.MainActivity t12}\n") == "com.example.my_app")
        #expect(DeviceScreen.androidApp("  mResumedActivity: ActivityRecord{1a2b u0 com.example.app/com.example.app.Main t12}") == "com.example.app")
        #expect(DeviceScreen.androidApp("nothing") == nil)
    }
}
