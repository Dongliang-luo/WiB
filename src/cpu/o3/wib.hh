#ifndef __CPU_O3_WIB_HH__
#define __CPU_O3_WIB_HH__

#include <queue>
#include <unordered_map>
#include <vector>

#include "cpu/inst_seq.hh"
#include "cpu/o3/dyn_inst_ptr.hh"

namespace gem5
{
namespace o3
{

class WIB
{
  public:
    explicit WIB(unsigned capacity);
    ~WIB();

    // tracking a missed load
    void loadMissed(InstSeqNum load);

    // instr if load dependant 
    void insert(const DynInstPtr &inst, InstSeqNum load);

    // ininsert IQ when load returns
    void loadCompleted(InstSeqNum load);

    // max instr (oldest) that can go back
    void select(unsigned max, std::vector<DynInstPtr> &out);

    // squashing logic
    void squash(InstSeqNum seq);

    // hitting capacity
    bool full() const { return numInsts >= capacity; }

    // check if any instr and go back IQ
    bool hasEligible() const { return !eligible.empty(); }

  private:
    struct OlderFirst
    {
        bool operator()(const DynInstPtr &a, const DynInstPtr &b) const;
    };

    // bit vector for loads
    std::unordered_map<InstSeqNum, std::vector<DynInstPtr>> waiting;

    // instr whose load ret
    std::priority_queue<DynInstPtr, std::vector<DynInstPtr>, OlderFirst>
        eligible;

    unsigned capacity;      // WIB size
    unsigned numInsts = 0;  // instr in wib
};

}
} 

#endif // __CPU_O3_WIB_HH__
