import Foundation
import Testing
@testable import TVCore

@Test func liveChatsFollowThePlatformsProtocol() {
    #expect(LiveChats.make("bilibili", room: "21452505") is BilibiliLiveChat)
    #expect(LiveChats.make("douyu", room: "9999") is DouyuLiveChat)
    #expect(LiveChats.make("huya", room: "1995") is HuyaLiveChat)
    #expect(LiveChats.make(nil, room: "9999") == nil)
    #expect(LiveChats.make("douyin", room: "9999") == nil)
    #expect(LiveChats.make("douyu", room: "lpl") == nil)
    // Rooms a playlist reaches through a relay (#10194).
    for (address, kind, id) in [("http://relay.example/cdn/huya/11342424.flv", "huya", "11342424"), ("https://relay.example/douyu.php?id=9999", "douyu", "9999"),
                                ("https://relay.example/live?platform=bilibili&rid=6", "bilibili", "6"), ("https://live.douyin.com/80017709309", "douyin", "80017709309"),
                                ("https://relay.example/bili/21452505.m3u8?token=a", "bilibili", "21452505")] {
        let room = LiveChats.relayedRoom(URL(string: address)!)
        #expect(room?.kind == kind && room?.id == id, Comment(rawValue: address))
    }
    for address in ["https://tx.hls.huya.com/src/1394575547-1394575547-0-0-10057-A-0-1.m3u8", "https://openhls-hw.douyucdn2.cn/live/100r_2000.m3u8", "https://relay.example/huya/list.m3u8",
                    "https://relay.example/cctv/1.m3u8", "https://www.douyu.com/member/login", "https://example.com/live?id=5"] {
        #expect(LiveChats.relayedRoom(URL(string: address)!) == nil, Comment(rawValue: address))
    }
    #expect(LiveChats.make(relayed: URL(string: "https://relay.example/huya/3.m3u8")!, plugins: []) is HuyaLiveChat)
    #expect(LiveChats.make(relayed: URL(string: "https://relay.example/douyin/3.m3u8")!, plugins: []) == nil)
}

@Test func douyuPacketsFrameSTTMessages() {
    let packet = DouyuLiveChat.packet("type@=mrkl/")
    // Length (from the second copy) twice, type 689, two zero bytes, the text and a NUL.
    #expect([UInt8](packet) == [20, 0, 0, 0, 20, 0, 0, 0, 0xB1, 0x02, 0, 0] + Array("type@=mrkl/".utf8) + [0])
    #expect(DouyuLiveChat.messages(packet) == [["type": "mrkl"]])
}

@Test func huyaPushedCommentsBecomeComments() {
    func pushed(uri: Int64, _ message: Data) -> Data {
        var push = TarsWriter()
        push.int(0, tag: 0); push.int(uri, tag: 1); push.bytes(message, tag: 2); push.int(0, tag: 3)
        var command = TarsWriter()
        command.int(7, tag: 0); command.bytes(push.data, tag: 1)
        return command.data
    }
    func notice(_ text: String, color: Int64) -> Data {
        // Sender {uid, imid, nickname} as a struct (type 10 … 11), a few fields, the text, then the format struct.
        var sender = TarsWriter()
        sender.int(123_456_789_012, tag: 0); sender.int(0, tag: 1); sender.string("viewer", tag: 2)
        var format = TarsWriter()
        format.int(color, tag: 0); format.int(4, tag: 1)
        var notice = TarsWriter()
        notice.int(0, tag: 1); notice.int(0, tag: 2); notice.string(text, tag: 3); notice.int(-1, tag: 4)
        return Data([0x0A]) + sender.data + [0x0B] + notice.data + [0x6A] + format.data + [0x0B]
    }
    let comment = HuyaLiveChat.comment(pushed(uri: 1400, notice("666 主播好", color: 0x9AFF02)))
    #expect(comment?.text == "666 主播好")
    #expect(comment?.color == 0x9AFF02)
    #expect(HuyaLiveChat.comment(pushed(uri: 1400, notice("hi", color: -1)))?.color == 0xFFFFFF)
    #expect(HuyaLiveChat.comment(pushed(uri: 8006, notice("hi", color: 0))) == nil)
    #expect(HuyaLiveChat.comment(HuyaLiveChat.heartbeat) == nil)
    #expect(HuyaLiveChat.comment(Data([0x0D, 0x00])) == nil)
}
