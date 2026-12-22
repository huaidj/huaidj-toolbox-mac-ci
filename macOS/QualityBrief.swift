import Foundation
// Generated from the shared brief rules. Keep the input array unchanged.
struct QualityBrief {
    let status: String
    let title: String
    let next: String
    let advanced: String
    static func from(_ r: [String]) -> QualityBrief {
        let labels = ["原判定", "文件或错误", "频谱与完整性", "解码与帧数", "说明"]
        let details = r.enumerated().map { i, v in
            (i < labels.count ? labels[i] : "附加项") + "　" + v
        }.joined(separator: "\n")
        func make(_ status: String, _ title: String, _ next: String) -> QualityBrief {
            QualityBrief(status: status, title: title, next: next, advanced: details)
        }
        guard r.count == 5, r.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              ["未见异常","需复核","无法判断"].contains(r[0]) else { return make("无法判断", "结果无法确认", "请重新检测") }
        if r[1].contains("CRC 校验失败") { return make("无法判断", "文件校验失败", "换一份源文件再检测") }
        if r[1].contains("WAV 声明长度异常") { return make("无法判断", "WAV 长度异常", "核对原文件是否完整") }
        if r[1].contains("解码报错") { return make("无法判断", "音频解码失败", "检查源文件后重试") }
        if r[1].contains("MP3 帧") { return make("无法判断", "MP3 帧未核实", "检查源文件后重试") }
        if r[1].contains("PCM 不完整") { return make("无法判断", "音频数据不完整", "换一份源文件再检测") }
        if r[1].contains("文件不可读") { return make("无法判断", "文件暂时无法读取", "确认文件可读后重试") }
        if r[1].contains("受保护内容不支持") { return make("无法判断", "不支持此文件", "选择普通本地音频") }
        if r[2] == "检测未完成" { return make("无法判断", "检测未完成", "检查文件和检测组件后重试") }
        if r[2] == "声明与解码长度不一致" && r[3].contains("少 ") { return make("需复核", "音频比标注短", "对照原件检查结尾") }
        if r[2] == "声明与解码长度不一致" && r[3].contains("多 ") { return make("需复核", "音频比标注长", "对照原件核对时长") }
        if r[2] == "声明与解码长度不一致" { return make("需复核", "音频时长不符", "对照原件核对时长") }
        if r[4].contains("后缀与实际容器不一致") { return make("需复核", "文件格式与后缀不符", "核对文件格式") }
        if r[4].contains("存在满幅样本") { return make("需复核", "可能有失真", "试听音量最大的片段") }
        if r[4].contains("较粗网格") { return make("需复核", "位深需要复核", "核对原始导出设置") }
        if r[3].contains("总帧数未知") { return make("无法判断", "无法确认结尾完整", "对照原件检查结尾") }
        if r[1].contains("编码类别未确认") { return make("无法判断", "编码类型未确认", "核对源文件格式") }
        if r[0] == "需复核" { return make("需复核", "需要复核", "查看高级详情") }
        if r[2].contains("静音或有效样本不足") { return make("无法判断", "静音或片段太短", "换用更长的有声片段") }
        if r[2].contains("原采样率较低") { return make("无法判断", "采样率限制了判断", "如有原始录音，可作对照") }
        if r[4].contains("网格不一致") { return make("无法判断", "不同片段或声道的位深有差异", "核对原始导出设置") }
        if r[4].contains("不能据此推断转码") { return make("无法判断", "高频下降，原因未定", "如需确认，请对照原始录音") }
        if r[4].contains("高频证据不足") { return make("无法判断", "高频证据不足", "") }
        if r[0] == "无法判断" { return make("无法判断", "无法判断", "查看高级详情") }
        if r[0] == "未见异常" && r[3].hasPrefix("完整解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") && r[1].contains("μ-law 有损压扩") { return make("未见异常", "μ-law 有损压扩，未见异常", "") }
        if r[0] == "未见异常" && r[3].hasPrefix("完整解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") && r[1].contains("A-law 有损压扩") { return make("未见异常", "A-law 有损压扩，未见异常", "") }
        if r[0] == "未见异常" && r[3].hasPrefix("完整解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") { return make("未见异常", "未见异常", "") }
        if r[0] == "未见异常" && r[3].hasPrefix("帧数吻合，已解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") && r[1].contains("μ-law 有损压扩") { return make("未见异常", "μ-law 有损压扩，未见异常", "") }
        if r[0] == "未见异常" && r[3].hasPrefix("帧数吻合，已解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") && r[1].contains("A-law 有损压扩") { return make("未见异常", "A-law 有损压扩，未见异常", "") }
        if r[0] == "未见异常" && r[3].hasPrefix("帧数吻合，已解码 ") && r[3].contains(" · 0 个满幅样本") && r[2].hasPrefix("前 / 中 / 后") && r[2].contains("未见陡降") { return make("未见异常", "未见异常", "") }
        return make("无法判断", "结果无法确认", "请重新检测")
    }
}
