#import "Battle.h"
#import "BattleGrid.h"

static inline BCell bAt(id t) { return (BCell){ Clamp(jint(t,@"x"),-1,BSide), Clamp(jint(t,@"y"),-1,BSide) }; }
static inline int bSize(id t) { return Clamp(jintOr(t,@"size",1),1,4); }
static inline NSString *bName(BCell c) { return BattleCell(c.x,c.y); }
static inline BOOL bEqual(BCell a, BCell b) { return a.x == b.x && a.y == b.y; }
static inline BCell bMin(BCell a, BCell b) { return (BCell){MIN(a.x,b.x), MIN(a.y,b.y)}; }
static inline BCell bMax(BCell a, BCell b) { return (BCell){MAX(a.x,b.x), MAX(a.y,b.y)}; }
static inline BOOL bParse(NSString *s, BCell *out) {
    if (![s isKindOfClass:[NSString class]]) return NO;
    NSString *v = s.trimmed;
    return v.length <= 4 && v.UTF8String && bRead(v.UTF8String,out) && strlen(v.UTF8String) == v.length;
}
BCell bCell(NSString *text);
BCell bInMap(NSString *text, int w, int h);
void bGrid(BGrid *g, NSDictionary *map, BOOL openDoors);
void bOccupy(BGrid *g, NSDictionary *t, BOOL block);
OD *bPlan(NSDictionary *a, NSMutableArray *notes);
OD *bChecked(NSDictionary *m);
OD *bEdge(BCell c, NSString *side, NSString *kind);
NSString *bEncode(int w, int h, BOOL (^has)(int x, int y));
void bLook(OD *s, NSDictionary *walker, NSArray *via);
OD *bSince(NSDictionary *old, NSDictionary *s, NSString *note, NSString *detail, BOOL active);
OD *bFind(NSDictionary *s, NSString *text);
OD *bToken(NSDictionary *s, NSString *key);
OD *bNewToken(NSDictionary *s, NSDictionary *seat, NSString *name, BCell at);
void bPlaceParty(OD *s, GameState *game);
NSString *bTurn(GameState *game);
