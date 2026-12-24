#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <iostream>
#include <limits>
#include <memory>
#include <mutex>
#include <numeric>
#include <stdexcept>
#include <shared_mutex>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#ifdef __CUDACC__
#include <cuda_runtime.h>
#define HD __host__ __device__
#define CUDA_CHECK(call) do { auto err = (call); if (err != cudaSuccess) { \
  cerr << #call << ": " << cudaGetErrorString(err) << " at line " << __LINE__ << endl; exit(1); } } while (0)
#else
#define HD
#endif

using namespace std;
using u64 = uint64_t;
using u128 = __uint128_t;
using Factors = vector<pair<u64, int>>;
using Clock = chrono::steady_clock;
constexpr u64 EDGE_LIMIT = 9000000000000000000ULL;
constexpr u64 DEFAULT_MIN = 100000000000000ULL;
constexpr u64 DEFAULT_MAX = DEFAULT_MIN * 10 - 1;
constexpr unsigned K_CHUNK = 256;
constexpr unsigned LANES = 256;
constexpr unsigned MAX_BLOCKS = 256;
constexpr unsigned MAX_CHOICES = 8192;
constexpr char OUTPUT_FILE[] = "PerfectCuboid_GenResults_cuda.txt";
constexpr char EULER_OUTPUT_FILE[] = "EulerBrick_GenResults_cuda.txt";
constexpr char PROGRESS_FILE[] = "PerfectCuboid_Progress_cuda.txt";

u64 floor_sqrt_u128(u128 n) {
  // All callers bound n <= 3 * EDGE_LIMIT^2, so the seed and root+1 fit u64.
  u64 r = static_cast<u64>(sqrtl(static_cast<long double>(n)));
  while ((u128)r * r > n) --r;
  while ((u128)(r + 1) * (r + 1) <= n) ++r;
  return r;
}

bool square(u128 n, u64 &r) {
  r = floor_sqrt_u128(n);
  return (u128)r * r == n;
}
inline u64 mulmod64(u64 a, u64 b, u64 m) {
  return static_cast<u128>(a) * b % m;
}

static u64 powmod64(u64 a, u64 b, u64 m) {
  u64 res = 1 % m;
  for (a %= m; b; b >>= 1, a = mulmod64(a, a, m)) {
    if (b & 1)
      res = mulmod64(res, a, m);
  }
  return res;
}

static bool is_prime64(u64 n) {
  if (n < 2)
    return false;
  if (n == 2 || n == 3 || n == 5 || n == 7)
    return true;
  if (n % 2 == 0 || n % 3 == 0 || n % 5 == 0)
    return false;

  u64 d = n - 1;
  int r = 0;
  while ((d & 1) == 0) {
    d >>= 1;
    ++r;
  }

  for (u64 a : {2ULL, 325ULL, 9375ULL, 28178ULL, 450775ULL,
                9780504ULL, 1795265022ULL}) {
    if (a >= n)
      continue;
    u64 x = powmod64(a, d, n);
    if (x == 1 || x == n - 1)
      continue;
    bool composite = true;
    for (int i = 0; i < r - 1; ++i) {
      x = mulmod64(x, x, n);
      if (x == n - 1) {
        composite = false;
        break;
      }
    }
    if (composite)
      return false;
  }
  return true;
}

static u64 pollard_rho(u64 n, u64 c) {
  auto f = [&](u64 x) {
    return static_cast<u64>(((u128)mulmod64(x, x, n) + c) % n);
  };
  u64 x = 2;
  u64 y = 2;
  u64 d = 1;

  while (d == 1) {
    x = f(x);
    y = f(f(y));
    u64 diff = x > y ? x - y : y - x;
    d = std::gcd(diff, n);
    if (x == y)
      return n;
  }
  return d;
}

static vector<uint32_t> g_small_primes;
static constexpr uint32_t SMALL_PRIME_LIMIT = 1000;

static void init_small_primes() {
  vector<bool> sieve(SMALL_PRIME_LIMIT + 1, true);
  sieve[0] = sieve[1] = false;
  for (uint32_t i = 2; (u64)i * i <= SMALL_PRIME_LIMIT; ++i)
    if (sieve[i])
      for (u64 j = (u64)i * i; j <= SMALL_PRIME_LIMIT; j += i) sieve[j] = false;
  g_small_primes.clear();
  g_small_primes.reserve(200);
  for (uint32_t i = 2; i <= SMALL_PRIME_LIMIT; ++i)
    if (sieve[i]) g_small_primes.push_back(i);
}

// Brent 版 Pollard rho：批量累积差值乘积，每 128 步求一次 gcd
static u64 pollard_brent_c(u64 n, u64 c) {
  if (n % 2 == 0) return 2;
  if (n % 3 == 0) return 3;
  u64 y = 2;
  if (c >= n) c = 1 + (c % (n - 1));
  const u64 m = 128;
  u64 g = 1, r = 1, q = 1, x = 0, ys = 0;
  auto f = [&](u64 v) {
    return static_cast<u64>(((u128)mulmod64(v, v, n) + c) % n);
  };
  while (g == 1) {
    x = y;
    q = 1;   // 2026-12-12: 每轮重置累积积
    for (u64 i = 0; i < r; ++i) y = f(y);
    u64 k = 0;
    while (k < r && g == 1) {
      ys = y;
      u64 lim = m < (r - k) ? m : (r - k);
      for (u64 i = 0; i < lim; ++i) {
        y = f(y);
        u64 diff = x > y ? x - y : y - x;
        if (diff == 0) { q = 0; break; }
        q = mulmod64(q, diff, n);
      }
      g = std::gcd(q, n);
      k += lim;
    }
    r <<= 1;
    if (g == 1 && r > (1ULL << 18)) return n;   // 2026-12-12: 原 2^32 会跑几十亿次迭代
  }
  if (g == n) {
    do {
      ys = f(ys);
      u64 diff = x > ys ? x - ys : ys - x;
      g = std::gcd(diff, n);
    } while (g == 1);
  }
  return g;
}

static void factorize_impl(u64 n, vector<pair<u64, int>> &out) {
  if (n == 1)
    return;
  if (is_prime64(n)) {
    for (auto &[p, e] : out) {
      if (p == n) {
        ++e;
        return;
      }
    }
    out.push_back({n, 1});
    return;
  }

  // 2026-12-12: 先用 Brent 换几个 c 试，失败再交给 Floyd（Floyd 递增 c 稳定收敛）
  u64 d = n;
  for (u64 c = 1; c <= 8 && (d == n || d <= 1); ++c) {
    d = pollard_brent_c(n, c);
    if (d != n && d > 1) break;
  }
  if (d == n || d <= 1) {
    for (u64 c = 1; d == n || d <= 1; ++c)
      d = pollard_rho(n, c);
  }
  factorize_impl(d, out);
  factorize_impl(n / d, out);
}

vector<pair<u64, int>> factorize_uncached(u64 n) {
  if (n == 0)
    return {};

  vector<pair<u64, int>> factors;
  // 2026-12-12: 改用筛表（<1000 的全部 168 个素数），并在 p²>n 时提前退出
  for (uint32_t p : g_small_primes) {
    if ((u64)p * p > n) break;
    if (n % p == 0) {
      int e = 0;
      do {
        n /= p;
        ++e;
      } while (n % p == 0);
      factors.push_back({p, e});
    }
  }
  if (n > 1) factorize_impl(n, factors);
  return factors;
}

shared_mutex factor_cache_mutex;
unordered_map<u64, Factors> factor_cache;
constexpr size_t FACTOR_CACHE_LIMIT = 262144;

bool cached_factorization(u64 n, Factors &factors) {
  shared_lock<shared_mutex> guard(factor_cache_mutex);
  auto found = factor_cache.find(n);
  if (found == factor_cache.end()) return false;
  factors = found->second;
  return true;
}

void cache_factorization(u64 n, const Factors &factors) {
  unique_lock<shared_mutex> guard(factor_cache_mutex);
  if (factor_cache.size() < FACTOR_CACHE_LIMIT)
    factor_cache.emplace(n,factors);
}

Factors factorize_cached(u64 n) {
  Factors factors;
  if (cached_factorization(n,factors)) return factors;
  factors = factorize_uncached(n);
  cache_factorization(n,factors);
  return factors;
}

// Small k occur on many different faces. Share an immutable smallest-prime-factor
// table. For consecutive large k, strip small primes at their multiples in a chunk.
constexpr unsigned SPF_END = 65536;
array<unsigned, SPF_END> spf{};
void init_spf() {
  for (unsigned p = 2; p < SPF_END; ++p) {
    if (spf[p]) continue;
    for (unsigned j = p; j < SPF_END; j += p)
      if (!spf[j]) spf[j] = p;
  }
}

void factor_remainder(u64 n, Factors &out) {
  if (n >= SPF_END) {
    factorize_impl(n, out);
    return;
  }
  while (n > 1) {
    unsigned p = spf[n];
    int e = 0;
    do { n /= p; ++e; } while (n > 1 && spf[n] == p);
    out.emplace_back(p, e);
  }
}

void factor_k_chunk(u64 first, unsigned count, vector<Factors> &out, bool primitive) {
  out.resize(count);
  array<u64, K_CHUNK> rem;
  for (unsigned i = 0; i < count; ++i) {
    out[i].clear();
    rem[i] = primitive && (first+i)%4 == 2 ? 1 : first+i;
    if (rem[i] > 1 && cached_factorization(rem[i],out[i])) rem[i] = 1;
  }
  if (first + count > SPF_END && count >= 16) {
    for (unsigned p : g_small_primes) {
      if (u64(p)*p > first + count - 1) break;
      for (unsigned i = (p-first%p)%p; i < count; i += p) {
        if (rem[i] == 1) continue;
        int e = 0;
        do { rem[i] /= p; ++e; } while (rem[i]%p == 0);
        out[i].emplace_back(p,e);
      }
    }
  }
  for (unsigned i = 0; i < count; ++i) {
    if (rem[i] > 1) {
      if (count < 16 && rem[i] >= SPF_END) out[i] = factorize_uncached(rem[i]);
      else factor_remainder(rem[i], out[i]);
      cache_factorization(first+i,out[i]);
    }
  }
}

struct Options {
  u64 lo = DEFAULT_MIN, hi = DEFAULT_MAX;
  u64 u0 = 2, u1 = UINT64_MAX, v0 = 1, v1 = UINT64_MAX;
  u64 k0 = 1, k1 = UINT64_MAX; // All parameter slices use exclusive ends.
  unsigned workers = min(16u,max(1u,thread::hardware_concurrency()));
  bool primitive = true, perfect_only = false;
#ifdef __CUDACC__
  bool gpu = true;
#else
  bool gpu = false;
#endif
};

struct Face { u64 u,v,x,y,m,first,last; };
HD bool make_face(u64 u, u64 v, const Options &opt, Face &face) {
  if (v >= u || ((u ^ v) & 1) == 0) return false;
  u64 uv = u*v; // u^2 <= sqrt(2)*EDGE_LIMIT
  if (uv > opt.hi/2) return false;
  u64 odd = u*u - v*v, even = 2*uv;
  u64 x = odd < even ? odd : even, y = odd < even ? even : odd;
  if (y > opt.hi) return false;
  u64 first = 1 + (opt.lo-1)/y, last = opt.hi/y;
  if (first < opt.k0) first = opt.k0;
  if (last >= opt.k1) last = opt.k1-1;
  if (first > last) return false;
  u64 g = u, h = v;
  while (h) { u64 r = g%h; g = h; h = r; }
  if (g != 1) return false;
  face = {u,v,x,y,u*u+v*v,first,last};
  return true;
}

// Each allocation selects complementary prime powers whose product divides D.
// Products stay below D < 2^126. Two limbs also work on JetPack without device int128.
struct Wide { u64 lo, hi; };
Wide wide(u128 x) { return {static_cast<u64>(x), static_cast<u64>(x >> 64)}; }
HD Wide multiply(Wide a, Wide b) {
#ifdef __CUDA_ARCH__
  u64 carry = __umul64hi(a.lo,b.lo);
#else
  u64 carry = static_cast<u64>(((u128)a.lo*b.lo) >> 64);
#endif
  return {a.lo*b.lo, carry + a.lo*b.hi + a.hi*b.lo};
}

struct Choice { Wide left, right; unsigned radix; };
struct Job { u64 u,v,k,a,b,m,combinations; unsigned begin,end; };
struct Block { u64 first; unsigned job; };
struct Hit { u64 n; unsigned job; bool space; };
struct CandidateTriplet { u64 a,b,c; };
struct Input {
  Choice choices[MAX_CHOICES];
  Job jobs[MAX_BLOCKS];
  Block blocks[MAX_BLOCKS];
};
struct Batch {
  unique_ptr<Input> input = make_unique<Input>();
  unsigned nc = 0, nj = 0, nb = 0;
};

// p | k and p odd implies that splitting p between both divisors makes p | c.
// For primitive bricks such a prime power must go entirely to one side.
u64 prepare_choices(const Factors &base, const Factors &fk, bool primitive,
                    vector<Choice> &choices) {
  Factors total = base;
  for (auto [p,e] : fk) {
    auto it = find_if(total.begin(),total.end(),[p](auto f){ return f.first==p; });
    if (it == total.end()) total.emplace_back(p,2*e);
    else it->second += 2*e;
  }
  choices.clear();
  u64 combinations = 1;
  for (auto [p,e] : total) {
    int k_exponent = 0;
    for (auto [factor, exponent] : fk)
      if (factor == p) k_exponent = exponent;
    int base_exponent = e - 2*k_exponent;
    bool exclusive = primitive && (p & 1) && k_exponent > 0;
    u128 powers[128];
    powers[0] = 1;
    for (int j = 1; j <= e; ++j) powers[j] = powers[j-1]*p;
    unsigned radix = exclusive ? unsigned(base_exponent + 2)
                               : unsigned(e+1);
    for (int j = 0; j <= e; ++j) {
      if (exclusive && j > base_exponent && j < base_exponent + 2*k_exponent)
        continue;
      choices.push_back({wide(powers[j]),wide(powers[e-j]),radix});
    }
    combinations *= radix; // <= number of divisors <= 2*sqrt(D) <= 2*EDGE_LIMIT
  }
  return combinations;
}

template<unsigned Mod, u64 Mask>
HD bool residues(u64 n, u64 a, u64 b, bool &space) {
  unsigned nr = n%Mod, ar = a%Mod, br = b%Mod;
  unsigned ns = nr*nr%Mod;
  space = space && ((Mask >> ((ns + ar*ar)%Mod)) & 1);
  return (Mask >> ((ns + Mod - br*br%Mod)%Mod)) & 1;
}

HD bool third_edge_within_limit(u64 n, u64 b) {
#ifdef __CUDA_ARCH__
  u64 n_lo=n*n, n_hi=__umul64hi(n,n);
  u64 b_lo=b*b, b_hi=__umul64hi(b,b);
  u64 e_lo=EDGE_LIMIT*EDGE_LIMIT, e_hi=__umul64hi(EDGE_LIMIT,EDGE_LIMIT);
  u64 rhs_lo=b_lo+e_lo;
  u64 rhs_hi=b_hi+e_hi+(rhs_lo<b_lo);
  return n_hi<rhs_hi || (n_hi==rhs_hi && n_lo<=rhs_lo);
#else
  return (u128)n*n <= (u128)b*b+(u128)EDGE_LIMIT*EDGE_LIMIT;
#endif
}

HD bool screen(const Input &in, const Block &block, unsigned lane,
               bool perfect_only, Hit &hit) {
  const Job &j = in.jobs[block.job];
  u64 index = block.first + lane;
  if (index >= j.combinations) return false;
  Wide left{1,0}, right{1,0};
  for (unsigned pos = j.begin; pos < j.end;) {
    unsigned radix = in.choices[pos].radix;
    const Choice &ch = in.choices[pos + index%radix];
    left = multiply(left,ch.left);
    right = multiply(right,ch.right);
    index /= radix;
    pos += radix;
  }
  if (left.hi > right.hi || (left.hi == right.hi && left.lo >= right.lo)
      || ((left.lo ^ right.lo) & 1)) return false;
  u64 low = left.lo + right.lo;
  u64 high = left.hi + right.hi + (low < left.lo);
  if (high > 1) return false;
  u64 n = (high << 63) | (low >> 1);
  // Keep all three edge lengths within EDGE_LIMIT.
  if (n <= j.b || !third_edge_within_limit(n,j.b))
    return false;
  bool space = true;
  if (!residues<64,0x202021202030213ULL>(n,j.a,j.b,space) ||
      !residues<63,0x402483012450293ULL>(n,j.a,j.b,space) ||
      !residues<11,0x23bULL>(n,j.a,j.b,space) ||
      !residues<13,0x161bULL>(n,j.a,j.b,space)) return false;
  hit = {n,block.job,space};
  return !perfect_only || space;
}

#ifdef __CUDACC__
__global__ void search_divisors(const Input *in, bool perfect_only, Hit *hits,
                                unsigned *count) {
  Hit hit;
  if (screen(*in,in->blocks[blockIdx.x],threadIdx.x,perfect_only,hit))
    hits[atomicAdd(count,1u)] = hit; // At most MAX_BLOCKS*LANES hits.
}

__global__ void generate_faces(Options opt, u64 u0, u64 v0, unsigned vs,
                               unsigned size, Face *faces, unsigned *count) {
  unsigned i = blockIdx.x*blockDim.x + threadIdx.x;
  Face face;
  if (i < size && make_face(u0+i/vs,v0+i%vs,opt,face))
    faces[atomicAdd(count,1u)] = face;
}
#endif

struct Output {
  ofstream bricks, perfect, progress;
  mutex lock;
  unordered_set<string> seen_bricks, seen_perfect;
  atomic<u64> faces{0}, ks{0}, batches{0}, hits{0}, bricks_found{0}, perfect_found{0};
  atomic<u64> base_ns{0}, k_ns{0};
  Clock::time_point started = Clock::now();
  Output(bool perfect_only) {
    auto load_seen = [](const char *path, unordered_set<string> &seen) {
      ifstream input(path);
      string line;
      while (getline(input,line)) {
        istringstream row(line);
        string field;
        vector<u64> values;
        while (getline(row,field,',')) {
          u64 value=0;
          if (field.empty()) { values.clear(); break; }
          bool valid=true;
          for (char c : field) {
            if (c<'0' || c>'9' ||
                value>(UINT64_MAX-(c-'0'))/10) {
              valid=false;
              break;
            }
            value=value*10+(c-'0');
          }
          if (!valid) { values.clear(); break; }
          values.push_back(value);
        }
        if (values.size() < 6) continue;
        array<u64,3> edges = {{values[3],values[4],values[5]}};
        sort(edges.begin(),edges.end());
        seen.insert(to_string(edges[0])+","+to_string(edges[1])+","+to_string(edges[2]));
      }
    };
    load_seen(EULER_OUTPUT_FILE,seen_bricks);
    load_seen(OUTPUT_FILE,seen_perfect);
    perfect.exceptions(ios::failbit | ios::badbit);
    perfect.open(OUTPUT_FILE,ios::app);
    if (!perfect_only) {
      bricks.exceptions(ios::failbit | ios::badbit);
      bricks.open(EULER_OUTPUT_FILE,ios::app);
    }
    progress.exceptions(ios::failbit | ios::badbit);
    progress.open(PROGRESS_FILE,ios::app);
  }
  void verify(const Job &j, const Hit &hit, const Options &opt) {
    u128 n2 = (u128)hit.n*hit.n, b2 = (u128)j.b*j.b, a2 = (u128)j.a*j.a;
    u64 c, root;
    if (!square(n2-b2,c) || !square(a2+(u128)c*c,root) ||
        (opt.primitive && gcd(j.k,c) != 1)) return;
    bool is_perfect = hit.space && square(n2+a2,root);
    if (opt.perfect_only && !is_perfect) return;
    lock_guard<mutex> guard(lock);
    array<u64,3> edges = {{j.a,j.b,c}};
    sort(edges.begin(),edges.end());
    string key=to_string(edges[0])+","+to_string(edges[1])+","+to_string(edges[2]);
    auto write = [&](ostream &out) {
      out << j.u << ',' << j.v << ',' << j.k << ',' << j.a << ',' << j.b << ',' << c << endl;
    };
    if (!opt.perfect_only && seen_bricks.insert(key).second) {
      write(bricks);
      ++bricks_found;
    }
    if (is_perfect && seen_perfect.insert(key).second) {
      write(perfect);
      write(cout);
      ++perfect_found;
    }
  }
  void report(const char *state) {
    lock_guard<mutex> guard(lock);
    auto write = [&](ostream &out) {
      out << state << " elapsed_s=" << chrono::duration<double>(Clock::now()-started).count()
          << " faces=" << faces << " prepared_k=" << ks << " batches=" << batches
          << " screened_hits=" << hits << " euler=" << bricks_found << " perfect=" << perfect_found
          << " base_factor_worker_s=" << base_ns.load()/1e9
          << " k_factor_worker_s=" << k_ns.load()/1e9 << endl;
    };
    write(progress); write(cout);
  }
};

#ifdef __CUDACC__
template<class T> void device_alloc(T *&ptr, size_t count=1) {
  CUDA_CHECK(cudaMalloc(reinterpret_cast<void **>(&ptr),sizeof(T)*count));
}
template<class T> void pinned_alloc(T *&ptr, size_t count=1) {
  CUDA_CHECK(cudaMallocHost(reinterpret_cast<void **>(&ptr),sizeof(T)*count));
}

struct SearchSlot {
  cudaStream_t stream{};
  Input *host{}, *device{};
  unsigned *count{}, *host_count{};
  Hit *hits{}, *host_hits{};
  bool active = false;
  void init() {
    CUDA_CHECK(cudaStreamCreateWithFlags(&stream,cudaStreamNonBlocking));
    device_alloc(device); pinned_alloc(host);
    device_alloc(count); pinned_alloc(host_count);
    device_alloc(hits,MAX_BLOCKS*LANES); pinned_alloc(host_hits,MAX_BLOCKS*LANES);
  }
  void finish(Output &out, const Options &opt) {
    if (!active) return;
    CUDA_CHECK(cudaStreamSynchronize(stream));
    if (*host_count) {
      CUDA_CHECK(cudaMemcpyAsync(host_hits,hits,*host_count*sizeof(Hit),
                                 cudaMemcpyDeviceToHost,stream));
      CUDA_CHECK(cudaStreamSynchronize(stream));
      for (unsigned i=0; i<*host_count; ++i)
        out.verify(host->jobs[host_hits[i].job],host_hits[i],opt);
    }
    out.hits += *host_count;
    active = false;
  }
  template<class T> void upload(T *dst, T *pinned, const T *src, unsigned n) {
    copy_n(src,n,pinned);
    CUDA_CHECK(cudaMemcpyAsync(dst,pinned,n*sizeof(T),cudaMemcpyHostToDevice,stream));
  }
  void launch(const Batch &b, bool perfect_only) {
    upload(device->choices,host->choices,b.input->choices,b.nc);
    upload(device->jobs,host->jobs,b.input->jobs,b.nj);
    upload(device->blocks,host->blocks,b.input->blocks,b.nb);
    CUDA_CHECK(cudaMemsetAsync(count,0,sizeof(unsigned),stream));
    search_divisors<<<b.nb,LANES,0,stream>>>(device,perfect_only,hits,count);
    CUDA_CHECK(cudaGetLastError());
    CUDA_CHECK(cudaMemcpyAsync(host_count,count,sizeof(unsigned),cudaMemcpyDeviceToHost,stream));
    active = true;
  }
  ~SearchSlot() {
    if (!stream) return;
    CUDA_CHECK(cudaFree(device)); CUDA_CHECK(cudaFree(count)); CUDA_CHECK(cudaFree(hits));
    CUDA_CHECK(cudaFreeHost(host)); CUDA_CHECK(cudaFreeHost(host_count)); CUDA_CHECK(cudaFreeHost(host_hits));
    CUDA_CHECK(cudaStreamDestroy(stream));
  }
};
#endif

class Dispatcher {
  const Options &opt;
  Output &out;
#ifdef __CUDACC__
  SearchSlot slots[2];
  unsigned next = 0;
  mutex gpu_lock;
#endif
 public:
  Dispatcher(const Options &options, Output &output): opt(options), out(output) {
#ifdef __CUDACC__
    if (opt.gpu) for (auto &s : slots) s.init();
#endif
  }
  void submit(Batch &b) {
    if (!b.nb) return;
#ifdef __CUDACC__
    if (opt.gpu) {
      lock_guard<mutex> guard(gpu_lock);
      auto &slot = slots[next++ % 2];
      slot.finish(out,opt);
      slot.launch(b,opt.perfect_only);
    } else
#endif
    {
      u64 hits = 0;
      for (unsigned i=0; i<b.nb; ++i) {
        const auto &block = b.input->blocks[i];
        unsigned lanes = min<u64>(LANES,b.input->jobs[block.job].combinations-block.first);
        for (unsigned lane=0; lane<lanes; ++lane) {
          Hit hit;
          if (screen(*b.input,block,lane,opt.perfect_only,hit)) {
            out.verify(b.input->jobs[hit.job],hit,opt);
            ++hits;
          }
        }
      }
      out.hits += hits;
    }
    ++out.batches;
    b.nb = b.nc = b.nj = 0;
  }
  void add(Batch &b, Job j, const vector<Choice> &choices) {
    for (u64 first=0; first<j.combinations;) {
      if (b.nb == MAX_BLOCKS || b.nc + choices.size() > MAX_CHOICES) submit(b);
      unsigned job_id = b.nj++;
      j.begin = b.nc;
      copy(choices.begin(),choices.end(),b.input->choices+b.nc);
      b.nc += choices.size();
      j.end = b.nc;
      b.input->jobs[job_id] = j;
      do {
        b.input->blocks[b.nb++] = {first,job_id};
        first += LANES;
      } while (first < j.combinations && b.nb < MAX_BLOCKS);
    }
  }
  void finish() {
#ifdef __CUDACC__
    if (opt.gpu) for (auto &s : slots) s.finish(out,opt);
#endif
  }
};

struct FaceFactors {
  Face face;
  once_flag initialized;
  Factors base;
  explicit FaceFactors(Face f): face(f) {}
  void prepare(Output &out) {
    call_once(initialized,[&] {
      auto started = Clock::now();
      base = factorize_cached(face.y-face.x);
      auto plus = factorize_cached(face.y+face.x);
      // x,y have opposite parity and gcd(x,y)=1, hence gcd(y-x,y+x)=1.
      base.insert(base.end(),plus.begin(),plus.end());
      out.base_ns += chrono::duration_cast<chrono::nanoseconds>(Clock::now()-started).count();
    });
  }
};
struct Work { shared_ptr<FaceFactors> face; u64 first; unsigned count; };

// A bounded queue prevents a long k interval from materializing billions of tasks.
class WorkerPool {
  const Options &opt;
  Output &out;
  Dispatcher dispatcher;
  mutex lock;
  condition_variable ready, space;
  deque<Work> queue;
  bool closed = false;
  vector<thread> threads;
  void run() {
    Batch batch;
    vector<Factors> k_factors;
    vector<Choice> choices;
    while (true) {
      Work w;
      {
        unique_lock<mutex> guard(lock);
        ready.wait(guard,[&]{ return closed || !queue.empty(); });
        if (queue.empty()) break;
        w = move(queue.front()); queue.pop_front();
      }
      space.notify_one();
      w.face->prepare(out);
      auto started = Clock::now();
      factor_k_chunk(w.first,w.count,k_factors,opt.primitive);
      out.k_ns += chrono::duration_cast<chrono::nanoseconds>(Clock::now()-started).count();
      const Face &f = w.face->face;
      unsigned prepared = 0;
      for (unsigned i=0; i<w.count; ++i) {
        u64 k = w.first+i;
        if (opt.primitive && k%4 == 2) continue;
        u64 combinations = prepare_choices(w.face->base,k_factors[i],opt.primitive,choices);
        dispatcher.add(batch,{f.u,f.v,k,k*f.x,k*f.y,k*f.m,combinations,0,0},choices);
        ++prepared;
      }
      out.ks += prepared;
    }
    dispatcher.submit(batch);
  }
 public:
  WorkerPool(const Options &o, Output &s): opt(o),out(s),dispatcher(o,s) {
    for (unsigned i=0;i<opt.workers;++i) threads.emplace_back([this]{run();});
  }
  void push(Face f) {
    auto data = make_shared<FaceFactors>(f);
    ++out.faces;
    for (u64 first=f.first; first<=f.last;) {
      unsigned count = min<u64>(K_CHUNK,f.last-first+1);
      {
        unique_lock<mutex> guard(lock);
        space.wait(guard,[&]{return queue.size() < 4*size_t(opt.workers);});
        queue.push_back({data,first,count});
      }
      ready.notify_one();
      first += count;
      // Report even if one face occupies the producer for hours.
      if (Clock::now() >= next_report) {
        out.report("running");
        next_report = Clock::now()+chrono::seconds(60);
      }
    }
  }
  Clock::time_point next_report = Clock::now()+chrono::seconds(60);
  void finish() {
    { lock_guard<mutex> guard(lock); closed = true; }
    ready.notify_all();
    for (auto &t : threads) t.join();
    dispatcher.finish();
  }
};

constexpr unsigned U_TILE = 64, V_TILE = 512;
void search(const Options &opt, Output &out) {
  WorkerPool pool(opt,out);
#ifdef __CUDACC__
  Face *faces = nullptr, *host_faces = nullptr;
  unsigned *count = nullptr, *host_count = nullptr;
  cudaStream_t stream{};
  if (opt.gpu) {
    CUDA_CHECK(cudaStreamCreateWithFlags(&stream,cudaStreamNonBlocking));
    device_alloc(faces,U_TILE*V_TILE); pinned_alloc(host_faces,U_TILE*V_TILE);
    device_alloc(count); pinned_alloc(host_count);
  }
#endif
  for (u64 u=opt.u0; u<opt.u1; u+=U_TILE) {
    unsigned us = min<u64>(U_TILE,opt.u1-u);
    u64 v_end = min({opt.v1,u+us-1,opt.hi/(2*u)+1});
    for (u64 v=opt.v0; v<v_end; v+=V_TILE) {
      unsigned vs = min<u64>(V_TILE,v_end-v), size = us*vs;
#ifdef __CUDACC__
      if (opt.gpu) {
        CUDA_CHECK(cudaMemsetAsync(count,0,sizeof(unsigned),stream));
        generate_faces<<<(size+LANES-1)/LANES,LANES,0,stream>>>(opt,u,v,vs,size,faces,count);
        CUDA_CHECK(cudaGetLastError());
        CUDA_CHECK(cudaMemcpyAsync(host_count,count,sizeof(unsigned),cudaMemcpyDeviceToHost,stream));
        CUDA_CHECK(cudaStreamSynchronize(stream));
        if (!*host_count) continue;
        CUDA_CHECK(cudaMemcpyAsync(host_faces,faces,*host_count*sizeof(Face),cudaMemcpyDeviceToHost,stream));
        CUDA_CHECK(cudaStreamSynchronize(stream));
        for (unsigned i=0; i<*host_count; ++i) pool.push(host_faces[i]);
      } else
#endif
      {
        for (unsigned i=0; i<size; ++i) {
          Face face;
          if (make_face(u+i/vs,v+i%vs,opt,face)) pool.push(face);
        }
      }
    }
  }
  pool.finish();
#ifdef __CUDACC__
  if (opt.gpu) {
    CUDA_CHECK(cudaFree(faces)); CUDA_CHECK(cudaFree(count));
    CUDA_CHECK(cudaFreeHost(host_faces)); CUDA_CHECK(cudaFreeHost(host_count));
    CUDA_CHECK(cudaStreamDestroy(stream));
  }
#endif
}

bool parse_u64(const string &s,u64 &value) {
  if (s.empty()) return false;
  u64 v=0;
  for (char c:s) {
    if (c<'0'||c>'9'||v>(UINT64_MAX-(c-'0'))/10) return false;
    v=v*10+(c-'0');
  }
  value=v; return true;
}

bool candidate_numbers(const string &text,CandidateTriplet &candidate) {
  vector<u64> values;
  u64 value=0;
  bool in_number=false;
  for(char c:text) {
    if(c>='0'&&c<='9') {
      unsigned digit=c-'0';
      if(value>(UINT64_MAX-digit)/10) return false;
      value=value*10+digit;
      in_number=true;
    } else if(in_number) { values.push_back(value); value=0; in_number=false; }
  }
  if(in_number) values.push_back(value);
  if(values.size()<3) return false;
  candidate={values[values.size()-3],values[values.size()-2],values.back()};
  return candidate.a<=EDGE_LIMIT&&candidate.b<=EDGE_LIMIT&&candidate.c<=EDGE_LIMIT;
}

bool validate_candidate(const CandidateTriplet &candidate) {
  u128 a2=(u128)candidate.a*candidate.a;
  u128 b2=(u128)candidate.b*candidate.b;
  u128 c2=(u128)candidate.c*candidate.c;
  u64 ab=0,ac=0,bc=0,space=0;
  bool ok_ab=square(a2+b2,ab),ok_ac=square(a2+c2,ac);
  bool ok_bc=square(b2+c2,bc),ok_space=square(a2+b2+c2,space);
  cout<<"candidate "<<candidate.a<<','<<candidate.b<<','<<candidate.c
      <<" faces="<<ok_ab<<ok_ac<<ok_bc<<" space="<<ok_space;
  if(ok_ab||ok_ac||ok_bc) cout<<" face_roots="<<ab<<','<<ac<<','<<bc;
  if(ok_space) cout<<" space_root="<<space;
  cout<<endl;
  return ok_ab&&ok_ac&&ok_bc&&ok_space;
}

int main(int argc,char **argv) {
  init_small_primes();
  init_spf();
  Options opt;
  u64 decade=0, workers=opt.workers;
  vector<string> candidate_args;
  bool validate_only=false;
  bool min_set=false,max_set=false;
  for(int i=1;i<argc;++i) {
    string a=argv[i];
    if(a=="--all") opt.primitive=false;
    else if(a=="--primitive-only") opt.primitive=true;
    else if(a=="--perfect-only") opt.perfect_only=true;
    else if(a=="--validate-candidates") validate_only=true;
    else if(a.rfind("--candidate=",0)==0) candidate_args.push_back(a.substr(12));
    else if(a=="--cpu") opt.gpu=false;
    else if(a=="--gpu") opt.gpu=true;
    else if(a=="--decade"||a.rfind("--decade=",0)==0) {
      string s=a=="--decade"?(i+1<argc?argv[++i]:""):a.substr(9);
      if(!parse_u64(s,decade)||decade<1||decade>19) {cerr<<"decade must be 1..19"<<endl; return 1;}
    } else if(a=="--workers"||a.rfind("--workers=",0)==0) {
      string s=a=="--workers"?(i+1<argc?argv[++i]:""):a.substr(10);
      if(!parse_u64(s,workers)||!workers||workers>256) {cerr<<"invalid workers"<<endl;return 1;}
    } else if(a=="--u-start"||a.rfind("--u-start=",0)==0) {
      string s=a=="--u-start"?(i+1<argc?argv[++i]:""):a.substr(10);
      if(!parse_u64(s,opt.u0)) {cerr<<"invalid u-start"<<endl;return 1;}
    } else if(a=="--u-end"||a.rfind("--u-end=",0)==0) {
      string s=a=="--u-end"?(i+1<argc?argv[++i]:""):a.substr(8);
      if(!parse_u64(s,opt.u1)) {cerr<<"invalid u-end"<<endl;return 1;}
    } else if(a=="--v-start"||a.rfind("--v-start=",0)==0) {
      string s=a=="--v-start"?(i+1<argc?argv[++i]:""):a.substr(10);
      if(!parse_u64(s,opt.v0)) {cerr<<"invalid v-start"<<endl;return 1;}
    } else if(a=="--v-end"||a.rfind("--v-end=",0)==0) {
      string s=a=="--v-end"?(i+1<argc?argv[++i]:""):a.substr(8);
      if(!parse_u64(s,opt.v1)) {cerr<<"invalid v-end"<<endl;return 1;}
    } else if(a=="--k-start"||a.rfind("--k-start=",0)==0) {
      string s=a=="--k-start"?(i+1<argc?argv[++i]:""):a.substr(10);
      if(!parse_u64(s,opt.k0)) {cerr<<"invalid k-start"<<endl;return 1;}
    } else if(a=="--k-end"||a.rfind("--k-end=",0)==0) {
      string s=a=="--k-end"?(i+1<argc?argv[++i]:""):a.substr(8);
      if(!parse_u64(s,opt.k1)) {cerr<<"invalid k-end"<<endl;return 1;}
    } else if(a.rfind("--edge-min=",0)==0) {
      if(!parse_u64(a.substr(11),opt.lo)) return 1; min_set=true;
    } else if(a.rfind("--edge-max=",0)==0) {
      if(!parse_u64(a.substr(11),opt.hi)) return 1; max_set=true;
    } else {cerr<<"unknown option "<<a<<endl;return 1;}
  }
  if(decade && !min_set && !max_set) {
    opt.lo=1; for(u64 i=1;i<decade;++i) opt.lo*=10;
    opt.hi=min(EDGE_LIMIT,opt.lo*10-1);
  }
  if(opt.lo<1||opt.lo>opt.hi||opt.hi>EDGE_LIMIT||opt.u0<2||opt.u0>=opt.u1||
     opt.v0<1||opt.v0>=opt.v1||opt.k0<1||opt.k0>=opt.k1) {
    cerr<<"invalid range. Edge limit is "<<EDGE_LIMIT<<endl;return 1;
  }
  opt.workers=workers;
  if(validate_only) {
    if(candidate_args.empty()) {cerr<<"No candidates provided"<<endl;return 1;}
    bool all_valid=true;
    for(const string &arg:candidate_args) {
      CandidateTriplet candidate{};
      if(!candidate_numbers(arg,candidate)) {cerr<<"invalid candidate: "<<arg<<endl;return 1;}
      all_valid=validate_candidate(candidate)&&all_valid;
    }
    return all_valid?0:2;
  }
  u64 derived=static_cast<u64>(ceill(sqrtl(sqrtl(2.0L)*opt.hi)));
  opt.u1=min(opt.u1,derived+1);
  if(opt.u0>=opt.u1) {cerr<<"empty u range"<<endl;return 1;}
#ifndef __CUDACC__
  if(opt.gpu) {cerr<<"This binary was built without CUDA; pass --cpu"<<endl;return 1;}
#else
  cudaSetDeviceFlags(cudaDeviceScheduleBlockingSync);
#endif
  try {
    Output out(opt.perfect_only);
    cout<<"edge=["<<opt.lo<<','<<opt.hi<<"] u=["<<opt.u0<<','<<opt.u1
        <<") workers="<<opt.workers<<" backend="<<(opt.gpu?"GPU":"CPU")
        <<" primitive="<<opt.primitive<<" perfect_only="<<opt.perfect_only<<endl;
    search(opt,out);
    out.report("complete");
    cout<<"complete"<<endl;
  } catch(const exception &e) {cerr<<"run failed: "<<e.what()<<endl;return 1;}
  return 0;
}

