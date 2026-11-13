#include "cpu/o3/wib.hh"

#include <algorithm>

#include "cpu/o3/dyn_inst.hh"

namespace gem5
{
namespace o3
{

WIB::WIB(unsigned capacity) : capacity(capacity) {}
WIB::~WIB() {}

bool
WIB::OlderFirst::operator()(const DynInstPtr &a, const DynInstPtr &b) const
{
    return a->seqNum > b->seqNum;
}

void
WIB::loadMissed(InstSeqNum load)
{
    waiting[load];   // empty list
}

void
WIB::insert(const DynInstPtr &inst, InstSeqNum load)
{
    auto it = waiting.find(load);
    if (it != waiting.end())
        it->second.push_back(inst);
    else
        eligible.push(inst);   // load alr returned 
    ++numInsts;
}

void
WIB::loadCompleted(InstSeqNum load)
{
    auto it = waiting.find(load);
    if (it == waiting.end())
        return;
    for (auto &inst : it->second)
        eligible.push(inst);
    waiting.erase(it);
}

void
WIB::select(unsigned max, std::vector<DynInstPtr> &out)
{
    while (out.size() < max && !eligible.empty()) {
        DynInstPtr inst = eligible.top();
        eligible.pop();
        --numInsts;
        if (!inst->isSquashed())
            out.push_back(inst);
    }
}

void
WIB::squash(InstSeqNum seq)
{
    auto younger = [seq](const DynInstPtr &i) { return i->seqNum > seq; };

    for (auto it = waiting.begin(); it != waiting.end(); ) {
        auto &list = it->second;
        auto keep_end = std::remove_if(list.begin(), list.end(), younger);
        numInsts -= list.end() - keep_end;
        list.erase(keep_end, list.end());
        if (it->first > seq)
            it = waiting.erase(it);   // load is squashed
        else
            ++it;
    }

    // rebuild without squashed instr
    std::vector<DynInstPtr> keep;
    while (!eligible.empty()) {
        if (younger(eligible.top()))
            --numInsts;
        else
            keep.push_back(eligible.top());
        eligible.pop();
    }
    for (auto &inst : keep)
        eligible.push(inst);
}

}
}