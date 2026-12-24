// 角色卡、世界书的识别与导入
#import "Base.h"

/// 导入结果的草稿，先给用户核对，确认后才变成角色卡
OD *NewDraft(NSString *source);
NSArray *DraftReview(NSDictionary *d);
/// 写入一个“名称 + 数值”。返回 NO 表示不认识这个名称。
BOOL DraftPut(OD *d, NSString *label, int value, BOOL acceptUnknown);
OD *DraftToCharacter(NSDictionary *d);
NSArray *MissingAttrs(NSDictionary *d);

OD *ParseTextCard(NSString *input);
/// 每页为 {name, rows}；单元格为文字、数值、NSNull（空）或 MergedCell()
OD *ParseSheets(NSArray *sheets);
id MergedCell(void);

BOOL IsLorebook(id v);
NSArray *ParseLorebook(id v);
NSArray *TriggerLore(NSArray *entries, NSString *text);

BOOL IsPng(NSData *d);
BOOL IsTavern(id v);
/// {draft, lore}
OD *ParseTavern(id v);

/// {draft, text, lore, needsAi}
OD *ImportCard(NSString *name, NSData *data);
OD *ImportBook(NSString *name, NSData *data, NSString *role);
