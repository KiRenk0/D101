#import "MapUi.h"
#import "Battle.h"

/// 画布内部坐标以格为单位，左上角为 (0,0)。
CGPoint MapXY(NSString *cell);
NSString *MapCoord(CGPoint p);
CGRect MapBox(CGPoint a, CGPoint b);
int MapSide(NSDictionary *token);
/// 返回经过缩小、转正的原图，或把它按格切成 {tiles,tileHead}。
UIImage *MapSource(UIImage *photo);
OD *MapCut(UIImage *image, int w, int h, Job *job);
NSString *MapGridPicture(UIImage *image, int w, int h);
UIImage *MapJoin(NSDictionary *state, NSDictionary *previous, UIImage *base);

@protocol MapTouch <NSObject>
- (BOOL)mapBegin:(CGPoint)p;
- (void)mapDrag:(CGPoint)p;
- (void)mapEnd:(CGPoint)p;
- (void)mapCancel;
@end

@interface MapCanvas : UIView
@property (nonatomic, weak) id<MapTouch> input;
@property (nonatomic, readonly) NSDictionary *board;
@property (nonatomic, copy) NSString *selected;
@property (nonatomic, strong) NSSet *area;
@property (nonatomic, strong) NSArray *route;
@property (nonatomic) BOOL blocked;
@property (nonatomic) CGRect box;
@property (nonatomic, strong) NSDictionary *ping;
- (void)showBoard:(NSDictionary *)board game:(GameState *)game all:(BOOL)all source:(UIImage *)image;
- (void)clearMarks;
- (void)fitMap;
- (BOOL)inside:(CGPoint)p;
@end

/// 桌面上方的操作组和下方的提示、按钮。按钮项为 [文字, block]。
@interface MapDesk : UIView
@property (nonatomic, readonly) MapCanvas *canvas;
@property (nonatomic, readonly) UILabel *hint;
@property (nonatomic, readonly) UILabel *empty;
- (void)modes:(NSArray *)names selected:(int)i change:(OnInt)change;
- (void)commands:(NSArray *)items;
@end

UIViewController *MapEditPage(PlayRoom *room, NSDictionary *old);
