# keepfault.py ROOT FAULT: puts one fault into the copy of the compiler's source at ROOT (a clone made for it, never the tree you work in), for
# genkeep.py: its judge must see each. `no-conflicts` is another kind: a compiler that reports no conflict of views, to run what is refused.
# `list` prints the faults; `test ROOT` only says whether each finds its place once.
import sys
CL='        value = try self.valueUnion(value, cv);\n    }\n    // The body may store what one capture'
F={   # name: (the forms it should let through, module, old, new)
 'result-views-nothing':('gen_same gen_any gen_hold open cb_id own_id ...','ownership/origins','    return carryAs(self, ty, v, true);','    _ = .{ self, ty, v };\n    return .{};'),
 'closure-views-nothing':('cl_read cl_gives cl_cap_view cl_take_holder cl_view_holder','ownership/transfer',CL,CL.replace('try self.valueUnion(value, cv)','.{}')),
 'closure-store-forgotten':('cl_cap_store cl_param_store','ownership/transfer','if (!owned and caps.len > 1) for (caps, cap_values.items)','if (false and !owned and caps.len > 1) for (caps, cap_values.items)'),
 'task-keeps-nothing':('task_view task_gen task_same task_hold actor_task actor_view chan_task chan_view','ownership/origins','    for (ir.Call.args(node), args) |a, given| try markRunning(self, ty, lowering.argValue(a), given, out);\n    return .{ .loans = out };','    for (ir.Call.args(node), args) |a, given| try markRunning(self, ty, lowering.argValue(a), given, out);\n    return .{};'),
 'actor-task-keeps-nothing':('actor_task actor_view actor_handle_free','ownership/origins','    const out = try self.arena().dupe(Loan, v.loans);\n    const callee = ir.Call.callee(node);','    if (self.sema.isActorCall(node)) return .{};\n    const out = try self.arena().dupe(Loan, v.loans);\n    const callee = ir.Call.callee(node);'),
 'generic-homes-unasked':('chan_generic_owned actor_generic_owned','ownership/generic','    return addRequirement(self, pos, ty orelse return, .{ .param = 0, .pos = pos, .view = true, .home = home });','    if (pos != 0 or home == .closure) return;\n    return addRequirement(self, pos, ty orelse return, .{ .param = 0, .pos = pos, .view = true, .home = home });'),
 'channel-of-views':('chan_of_views','check/stdforms','''        return CallCheck.badCall(self, args, e, "a channel's values hold no view, and a''','''        if (args.len == 0) return CallCheck.badCall(self, args, e, "a channel's values hold no view, and a'''),
 'call-stores-nothing':('set put push map_put give each1 cl_owned_stores gen_callback_store gen_body_store','ownership/origins','    return absorbThroughViews(self, v, stored, v.loans, pos, via, depth);','    if (depth == null) return;\n    return absorbThroughViews(self, v, stored, v.loans, pos, via, depth);'),
 'no-conflicts':('','ownership/rules','    const l = self.findLoan(id, path, if (access == .read) .write else .any, null) orelse return null;',
    '    if (self.gpa.ptr != @as(*anyopaque, @ptrFromInt(8))) return null; // always so: no allocator is there\n    const l = self.findLoan(id, path, if (access == .read) .write else .any, null) orelse return null;',
    'ownership/state','        if (self.isViewed(root)) for (self.flows.items, self.vars.items, 0..) |f, v, holder| {',
    '        if (self.gpa.ptr != @as(*anyopaque, @ptrFromInt(8))) return null;\n        if (self.isViewed(root)) for (self.flows.items, self.vars.items, 0..) |f, v, holder| {'),
}
def put(root,f,dry=False):
    E=F[f][1:]; T={}
    for mod,a,b in (E[i:i+3] for i in range(0,len(E),3)):
        p=f'{root}/src/{mod}.zig'; s=open(p).read(); n=s.count(a)
        if dry: print(f'{n} {f}'); continue
        if n!=1: sys.exit(f'{f}: its place is there {n} times')
        T[p]=s.replace(a,b)
    for p,s in T.items(): open(p,'w').write(s)
    if T: print(f,'in place')
if sys.argv[1]=='list': print('\n'.join(f'{f}: {v[0]}' for f,v in F.items()))
elif sys.argv[1]=='test': [put(sys.argv[2],f,True) for f in F]
else: put(sys.argv[1],sys.argv[2])
