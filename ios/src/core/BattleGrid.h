// 纯整数网格。所有下标由校验过的 1–60 格边长算出，不依赖平台字长。
#pragma once

enum { BSide = 60, BCount = BSide * BSide, BUnit = 4096, BAny = 100000 };
typedef struct { int x, y; } BCell;
typedef struct {
    int w, h;
    char ground[BCount];
    unsigned char edge[(BSide + 1) * (BSide + 1)];
    unsigned char blocked[BCount], occupied[BCount];
} BGrid;

static inline int bInside(const BGrid *g, int x, int y) {
    return (unsigned)x < (unsigned)g->w && (unsigned)y < (unsigned)g->h;
}
static inline int bDist(BCell a, BCell b, int sa, int sb) {
    int x = a.x < b.x ? b.x - a.x + 1 - sa : a.x - b.x + 1 - sb;
    int y = a.y < b.y ? b.y - a.y + 1 - sa : a.y - b.y + 1 - sb;
    return x > y ? (x > 0 ? x : 0) : (y > 0 ? y : 0);
}
// 每格的上边和左边各占两位，一位挡路，一位挡视线。
static inline void bWall(BGrid *g, int x, int y, int north, int blind) {
    if ((unsigned)x <= (unsigned)g->w && (unsigned)y <= (unsigned)g->h)
        g->edge[y * (g->w + 1) + x] |= (blind ? 3 : 1) << (north ? 0 : 2);
}
static inline int bShut(const BGrid *g, int x, int y, int dx, int dy, int sight) {
    int i = (y + (dy > 0)) * (g->w + 1) + x + (dx > 0);
    return g->edge[i] & ((sight ? 2 : 1) << (dx ? 2 : 0));
}

// 中心连线恰好穿过格角时，两边有一边通就能看到。实心格本身可见。
static inline int bSees(const BGrid *g, BCell a, BCell b) {
    int x = a.x, y = a.y;
    if (!bInside(g, x, y) || !bInside(g, b.x, b.y)) return 0;
    int sx = b.x > x ? 1 : -1, sy = b.y > y ? 1 : -1;
    int nx = (b.x - x) * sx, ny = (b.y - y) * sy, ix = 0, iy = 0;
    while (ix < nx || iy < ny) {
        int side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx;
        if (!side) {
            int h = !bShut(g,x,y,sx,0,1) && g->ground[y*g->w+x+sx] != '#' && !bShut(g,x+sx,y,0,sy,1);
            int v = !bShut(g,x,y,0,sy,1) && g->ground[(y+sy)*g->w+x] != '#' && !bShut(g,x,y+sy,sx,0,1);
            if (!h && !v) return 0;
            x += sx; y += sy; ix++; iy++;
        } else if (side < 0) {
            if (bShut(g,x,y,sx,0,1)) return 0;
            x += sx; ix++;
        } else {
            if (bShut(g,x,y,0,sy,1)) return 0;
            y += sy; iy++;
        }
        if ((x != b.x || y != b.y) && g->ground[y*g->w+x] == '#') return 0;
    }
    return 1;
}
static inline int bCanSee(const BGrid *g, BCell a, int size, BCell b) {
    for (int y = 0; y < size; y++) for (int x = 0; x < size; x++)
        if (bSees(g, (BCell){a.x+x, a.y+y}, b)) return 1;
    return 0;
}
static inline void bView(const BGrid *g, BCell a, int size, int range, unsigned char *seen) {
    for (int y = 0, i = 0; y < g->h; y++) for (int x = 0; x < g->w; x++, i++) {
        BCell b = {x,y};
        if (!seen[i] && bDist(a,b,size,1) <= range && bCanSee(g,a,size,b)) seen[i] = 1;
    }
}
enum { BCircle, BSquare, BCone, BLine };
static inline int bHit(const BGrid *g, int shape, BCell a, BCell b, int length, BCell toward) {
    int dx = b.x - a.x, dy = b.y - a.y, ux = toward.x - a.x, uy = toward.y - a.y;
    if (shape == BSquare) return bDist(a,b,1,1) <= length && bSees(g,a,b);
    int span = 2 * length + 1;
    if (4 * (dx*dx + dy*dy) > span*span) return 0;
    if (shape == BCone || shape == BLine) {
        int along = dx*ux + dy*uy, off = dx*uy - dy*ux;
        if (off < 0) off = -off;
        if (along <= 0 || (shape == BCone ? 2*off > along : 4LL*off*off > ux*ux + uy*uy)) return 0;
    }
    return bSees(g,a,b);
}

static inline int bSolid(char c) { return c == '#' || c == '?'; }
static inline int bPass(char c) { return !bSolid(c) && c != 'o'; }
static inline int bFits(const BGrid *g, int x, int y, int size) {
    return bInside(g,x,y) && x + size <= g->w && y + size <= g->h;
}
static inline int bStop(const BGrid *g, BCell a, int size) {
    if (!bFits(g,a.x,a.y,size)) return 0;
    for (int y = a.y; y < a.y+size; y++) for (int x = a.x; x < a.x+size; x++) {
        int i = y*g->w+x;
        if (!bPass(g->ground[i]) || g->occupied[i] || g->blocked[i]) return 0;
    }
    return 1;
}
// 大型棋子的每一格都要能通过；斜走不能擦墙角。困难地形只加一次费用。
static inline int bStep(const BGrid *g, int x, int y, int size, int dx, int dy) {
    if (!bFits(g,x+dx,y+dy,size)) return 0;
    int cost = 1;
    for (int cy = y; cy < y+size; cy++) for (int cx = x; cx < x+size; cx++) {
        int i = (cy+dy)*g->w+cx+dx;
        if (!bPass(g->ground[i]) || g->blocked[i]) return 0;
        if (g->ground[i] == '~') cost = 2;
        if (!dx || !dy) {
            if (bShut(g,cx,cy,dx,dy,0)) return 0;
        } else if (bSolid(g->ground[cy*g->w+cx+dx]) || bSolid(g->ground[(cy+dy)*g->w+cx]) ||
                   bShut(g,cx,cy,dx,0,0) || bShut(g,cx,cy,0,dy,0) ||
                   bShut(g,cx+dx,cy,0,dy,0) || bShut(g,cx,cy+dy,dx,0,0)) return 0;
    }
    return cost;
}

// 带索引的小根堆，每格至多入堆一次。按费用、斜走次数、格子序号排序，避免在 armv7 上乘法溢出。
typedef struct {
    int cost[BCount];
    short from[BCount], heap[BCount], pos[BCount];
    int count;
} BWalk;
static inline int bBefore(BWalk *r, int i, int j) {
    return r->cost[i] < r->cost[j] || (r->cost[i] == r->cost[j] && i < j);
}
static inline void bPut(BWalk *r, int i, int cell) { r->heap[i] = cell; r->pos[cell] = i; }
static inline void bPush(BWalk *r, int cell) {
    int i = r->pos[cell];
    if (i < 0) i = r->count++;
    while (i && bBefore(r,cell,r->heap[(i-1)/2])) {
        bPut(r,i,r->heap[(i-1)/2]); i = (i-1)/2;
    }
    bPut(r,i,cell);
}
static inline int bPop(BWalk *r) {
    int top = r->heap[0], last = r->heap[--r->count], i = 0;
    while (i*2+1 < r->count) {
        int k = i*2+1;
        if (k+1 < r->count && bBefore(r,r->heap[k+1],r->heap[k])) k++;
        if (!bBefore(r,r->heap[k],last)) break;
        bPut(r,i,r->heap[k]); i = k;
    }
    if (r->count) bPut(r,i,last);
    r->pos[top] = -1;
    return top;
}
static inline void bWalk(const BGrid *g, BCell start, int size, int budget, int goal, BWalk *r) {
    static const int dirs[8][2] = {{0,-1},{1,0},{0,1},{-1,0},{1,-1},{1,1},{-1,1},{-1,-1}};
    r->count = 0;
    for (int i = 0; i < g->w*g->h; i++) { r->cost[i] = -1; r->pos[i] = -1; r->from[i] = -1; }
    if (!bFits(g,start.x,start.y,size)) return;
    int s = start.y*g->w+start.x;
    r->cost[s] = 0; bPush(r,s);
    while (r->count) {
        int i = bPop(r);
        if (i == goal) return;
        for (int d = 0; d < 8; d++) {
            int dx = dirs[d][0], dy = dirs[d][1];
            int step = bStep(g,i%g->w,i/g->w,size,dx,dy);
            if (!step) continue;
            int next = i + dx + dy*g->w, cost = r->cost[i] + step*BUnit + (d >= 4);
            if (cost/BUnit > budget || (r->cost[next] >= 0 && r->cost[next] <= cost)) continue;
            r->cost[next] = cost; r->from[next] = i; bPush(r,next);
        }
    }
}

// 仅接受一至两个英文字母和 1–99 的行号，大小写不敏感。
static inline int bRead(const char *s, BCell *out) {
    int x = 0, y = 0, i = 0;
    while (i < 2 && ((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z'))) {
        x = 26*x + (s[i] & 31); i++;
    }
    if (!i || s[i] < '1' || s[i] > '9') return 0;
    y = s[i++] - '0';
    if (s[i] >= '0' && s[i] <= '9') y = y*10 + s[i++] - '0';
    if (s[i]) return 0;
    *out = (BCell){x-1,y-1}; return 1;
}
