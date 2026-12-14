// File-level handlers apply throughout this example, including inside containers.
// See handler_scopes.jai for choosing a representation at a particular call site.
#import "Basic";
using Toml :: #import, file "../module.jai";

main :: () {
    pointers_and_arrays();
    tagged_union();
    member_notes();
    dynamic_values();
}

Mode :: enum { SLOW; FAST; }

custom_to_value :: (mode: Mode) -> ok:=false, value:Value=.{} {
    return true, .{kind=.INT, int_value=ifx mode == .FAST then 11 else 10};
}
custom_from_value :: (v: Value, p: *Mode, name: string, parent: string) -> ok:=false {
    if v.kind != .INT || (v.int_value != 10 && v.int_value != 11) return;
    p.* = ifx v.int_value == 11 then Mode.FAST else Mode.SLOW;
    return true;
}

pointers_and_arrays :: () {
    // Pointers and arrays use the Mode handler. A distinct enum keeps its name.
    Inherited :: #type,isa Mode;
    Fallback :: #type,distinct Inherited;
    Options :: struct { mode: *Mode; fallback: Fallback; }
    fast := Mode.FAST;
    ok, text := Toml.type_to_string(Options.{mode=*fast});
    assert(ok && text == "mode=11\nfallback=\"SLOW\"\n", "%", text);
    ok=, options := Toml.string_to_type(text, Options);
    assert(ok && options.mode.* == .FAST && options.fallback == cast(Fallback, Mode.SLOW));

    // A null pointer keeps the configured null representation.
    ok, text = Toml.type_to_string(Options.{});
    assert(ok && text == "mode=\"~null~\"\nfallback=\"SLOW\"\n", "%", text);

    Node :: struct { modes: [2]Mode; next: *Node; }
    node_ok, node_text := Toml.type_to_string(Node.{modes=.[.FAST, .SLOW]});
    assert(node_ok && node_text == "modes=[11, 10]\nnext=\"~null~\"\n", "%", node_text);
    node_read, node := Toml.string_to_type(node_text, Node);
    assert(node_read && node.modes[0] == .FAST && node.modes[1] == .SLOW && !node.next);
}

tagged_union :: () {
    // Only the active member appears in the document.
    Choice :: union tag: enum { A; B; } = .A {
        .A,, mode: Mode = .FAST;
        .B,, count: int = ---;
    }
    union_ok, encoded := Toml.type_to_string(Choice.{});
    assert(union_ok && encoded == "mode=11\n", "%", encoded);
    union_read, choice := Toml.string_to_type(encoded, Choice);
    assert(union_read && choice.mode == .FAST);
    alternate, second := Toml.string_to_type("count=5", Choice);
    assert(alternate && second.tag == .B && second.count == 5);
}

// Use a note to choose between custom and default conversion for two fields of the same type.
Record :: struct {
    first: Mode; @numeric
    second: Mode;
}
custom_to_value :: (record: Record) -> ok:=false, value:Value=.{} {
    entries: [..]KeyValue;
    for member: type_info(Record).members {
        a := Any.{member.type, cast(*void, *record) + member.offset_in_bytes};
        if array_find(member.notes, "numeric") {
            ok, val := context.toml.type_to_value(a);
            if !ok return;
            array_add(*entries, .{key=member.name, value=val});
        } else {
            ok, val := Toml.default_type_to_value(a);
            if !ok return;
            array_add(*entries, .{key=member.name, value=val});
        }
    }
    return true, .{kind=.TABLE, table=entries};
}
custom_from_value :: (v: Value, p: *Record, name: string, parent: string) -> ok:=false {
    if v.kind != .TABLE return;
    for member: type_info(Record).members {
        found, field := Toml.table_find_value_by_key(*v, member.name);
        if !found return;
        a := Any.{member.type, cast(*void, p) + member.offset_in_bytes};
        if array_find(member.notes, "numeric") {
            if !context.toml.value_to_type(field.*, a, member.name, name) return;
        } else if !Toml.default_value_to_type(field.*, a, member.name, name) return;
    }
    return true;
}

member_notes :: () {
    ok, text := Toml.type_to_string(Record.{first=.FAST, second=.FAST});
    assert(ok && text == "first=11\nsecond=\"FAST\"\n", "%", text);
    read, record := Toml.string_to_type(text, Record);
    assert(read && record.first == .FAST && record.second == .FAST);
    bad := Toml.string_to_type("first='FAST'\nsecond='FAST'", Record);
    assert(!bad);
}

dynamic_values :: () {
    Dynamic :: struct { payload: Any; }
    Hidden :: struct { mode: Mode; }

    // The compiler cannot see through Any. Supply Hidden to discover its Mode field.
    hidden_mode := Hidden.{mode=.FAST};
    payload: Any = hidden_mode;
    document := Dynamic.{payload=payload};
    plain, plain_text := Toml.type_to_string(document);
    assert(plain && plain_text == "payload.mode=\"FAST\"\n", "%", plain_text);
    extra, extra_text := Toml.type_to_string(document, Type.[Hidden]);
    assert(extra && extra_text == "payload.mode=11\n", "%", extra_text);
    root, root_text := Toml.type_to_string(payload, Type.[Hidden]);
    assert(root && root_text == "mode=11\n");
    value_ok, value := Toml.type_to_value(payload, Type.[Hidden]);
    assert(value_ok && value.table[0].value.int_value == 11);

    // Reading into Any preserves the TOML value until we choose a destination type.
    any_ok, erased := Toml.value_to_type(value, Any);
    assert(any_ok && erased.type == type_info(Value));
    decoded, hidden := Toml.value_to_type(erased.value_pointer.(*Value).*, Hidden);
    assert(decoded && hidden.mode == .FAST);
    parsed, dynamic := Toml.string_to_type(extra_text, Dynamic);
    assert(parsed && dynamic.payload.type == type_info(Value));
    // Reading into Any stores a Toml.Value. Include that hidden type when writing it back.
    written, round_trip := Toml.type_to_string(dynamic, Type.[Toml.Value]);
    assert(written && round_trip == extra_text, "%", round_trip);

    // The same null setting applies when reading and writing.
    nil_read, empty := Toml.string_to_type("payload='nil'", Dynamic,, toml=.{null_value=.{kind=.STRING, string_value="nil"}});
    assert(nil_read && empty.payload.value_pointer == null);
    nil, nil_text := Toml.type_to_string(Dynamic.{},, toml=.{null_value=.{kind=.STRING, string_value="nil"}});
    assert(nil && nil_text == "payload=\"nil\"\n", "%", nil_text);

    // A TOML document needs a table at its root. A standalone Value can represent null.
    empty_root: Any;
    empty_ok := Toml.type_to_string(empty_root);
    assert(!empty_ok);
    null_ok, null_value := Toml.type_to_value(empty_root,, toml=.{null_value=.{kind=.INT, int_value=17}});
    assert(null_ok && null_value.kind == .INT && null_value.int_value == 17);

    // A handler can delegate an empty Any directly to the default serializer.
    default_ok, default_null := Toml.default_type_to_value(empty_root,, toml=.{null_value=.{kind=.INT, int_value=17}});
    assert(default_ok && default_null.kind == .INT && default_null.int_value == 17);
}
