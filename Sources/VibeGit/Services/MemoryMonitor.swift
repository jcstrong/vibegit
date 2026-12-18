import Foundation
import Darwin

enum MemoryMonitor {
    /// Returns physical footprint in MB (matches macOS Activity Monitor "Memory" column).
    static func currentMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else {
            return 0
        }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
