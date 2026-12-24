// 加入电脑开的房间。协议与 Windows 端一致，版本号须同步修改。
#import "Http.h"

enum { ROOM_PROTOCOL = 2, ROOM_PORT = 38917 };

/// 解析 aicoc://join 链接，返回 {host, port, code}；不是房间链接时返回 nil
OD *RoomLinkParse(NSString *s);

/// status：connecting、waiting、lobby、playing、offline、denied。属性可在任意线程读取，回调在后台线程。
@interface RoomGuest : NSObject
/// info：{host, port, code, name, token}
- (id)initWithInfo:(NSDictionary *)info;
@property (nonatomic, copy) void (^onChanged)(void);
@property (nonatomic, copy) void (^onFailed)(NSString *text);
@property (nonatomic, copy) void (^onToken)(NSString *token);
@property (readonly) NSString *status, *reason, *title, *system, *seatId;
/// 规则书给出的检定骰 {dice, low}
@property (readonly) OD *check;
/// 大厅里的空位 [{id, name, character: {name, occupation}}]
@property (readonly) NSArray *open;
@property (readonly) NSArray *seats, *log, *gates;
@property (readonly) OD *draft;
@property (readonly) BOOL busy;
- (void)start;
/// 掉线时操作会丢失，直接报错告诉用户
- (void)act:(NSDictionary *)message;
- (void)sit:(NSString *)seatId character:(NSDictionary *)character;
- (void)answer:(NSString *)gateId ok:(BOOL)ok;
- (void)close;
@end
