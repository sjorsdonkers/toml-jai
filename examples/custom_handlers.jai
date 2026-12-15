// Define custom_to_value and custom_from_value in the scope that needs them.
// Every other type uses the normal TOML conversion, including nested fields.
// Return false to fail the conversion. To delegate the current value to reflection,
// use default_type_to_value or default_value_to_type. For nested values, use
// context.toml.type_to_value and context.toml.value_to_type so the same handlers remain active.
// If the result refers to local storage, return a Toml.copy of it before leaving the handler.
main :: () {
    enum_as_int();
    keep_using_members();
    member_modifications();
    integer_keys_for_anonymous_members();
    arbitrary_binary_encoding();
    error_on_superfluous_keys();
    polymorphic_types_like_hashtable_support();
}

enum_as_int :: () {
    // By default enums are serialized as strings. We can change this to serialize them as their integer value.
    Paprika :: enum { GREEN; ORANGE; RED; }
    Basket :: struct {
        paprika: Paprika;
        everything_else: u8;
    }

    basket := Basket.{paprika=.ORANGE, everything_else=42};
    ok, text := Toml.type_to_string(basket); assert(ok);
    assert(text == "paprika=\"ORANGE\"\neverything_else=42\n", "%", text);
    ok=, plain := Toml.string_to_type("paprika=\"RED\"\neverything_else=3\n", Basket); assert(ok);
    assert(plain.paprika == .RED && plain.everything_else == 3);

    {
        custom_to_value :: (input: Paprika) -> ok:=false, toml:Value=.{} {
            return true, .{kind=.INT, int_value=cast(s64, input)};
        }
        custom_from_value :: (toml: Value, output: *Paprika, name:string, parent_name:string) -> ok:=false {
            expect(toml.kind, .INT, parent_name, name);
            if !array_find(type_info(Paprika).values, toml.int_value)
                return_with_error("Invalid paprika value %", toml.int_value);
            output.* = cast(Paprika, toml.int_value);
            return true;
        }

        ok, text = Toml.type_to_string(basket); assert(ok);
        assert(text == "paprika=1\neverything_else=42\n", "%", text);
        ok=, decoded := Toml.string_to_type("paprika=2\neverything_else=3\n", Basket); assert(ok);
        assert(decoded.paprika == .RED && decoded.everything_else == 3);

        // An erased root needs the concrete type to discover the Paprika handler.
        erased: Any = basket;
        ok, text = Toml.type_to_string(erased, Type.[Basket]); assert(ok);
        assert(text == "paprika=1\neverything_else=42\n", "%", text);
    }
}

keep_using_members :: () {
    Leaf :: struct { n: int; }
    Child :: struct { using leaf: Leaf; }
    Root :: struct { using child: Child; }

    input: Root;
    input.n = 77;
    ok, flat := Toml.type_to_string(input);
    assert(ok && flat == "n=77\n", "%", flat);

    // Keep the original member layout at every level and skip the type-info cache.
    unchanged :: (info: *Type_Info_Struct) -> result:*Type_Info_Struct=null {
        return info;
    }
    cfg := context.toml;
    cfg.modify_type_info = unchanged;
    ok=, text := Toml.type_to_string(input,, toml=cfg);
    assert(ok && text == "child.leaf.n=77\n", "%", text);
    read, result := Toml.string_to_type(text, Root,, toml=cfg);
    assert(read && result.n == 77);
}

member_modifications :: () {
    ThreeNamed :: struct {
        a: u8;
        b: u8; @omit
        c: u8;
    }

    input := ThreeNamed.{a=1, b=2, c=3};
    ok, text := Toml.type_to_string(input); assert(ok);
    assert(text == "a=1\nb=2\nc=3\n", "%", text);
    ok=, plain := Toml.string_to_type("a=4\nb=5\nc=6\n", ThreeNamed); assert(ok);
    assert(plain.a == 4 && plain.b == 5 && plain.c == 6);

    {
        // Copy the member list to keep the original offsets and type information.
        // The same procedure gives @omit its meaning when writing and reading.
        modified_info :: (info: *Type_Info_Struct) -> result:*Type_Info_Struct=null {
            if info != type_info(ThreeNamed) return Toml.modify_type_info_cached(info);
            members: [..]Type_Info_Struct_Member;
            for member: info.members {
                if array_find(member.notes, "omit") continue;
                m := member;
                if m.name == "a" m.name = "alpha";
                if m.name == "c" m.name = "gamma";
                array_add(*members, m);
            }
            modified := New(Type_Info_Struct, false);
            modified.* = info.*;
            modified.members = members;
            return modified;
        }

        cfg := context.toml;
        cfg.modify_type_info = modified_info;
        ok, text = Toml.type_to_string(input,, toml=cfg); assert(ok);
        assert(text == "alpha=1\ngamma=3\n", "%", text);
        ok=, decoded := Toml.string_to_type("alpha=4\ngamma=6\n", ThreeNamed,, toml=cfg); assert(ok);
        assert(decoded.a == 4 && decoded.b == 0 && decoded.c == 6);

        // The default flattener also consults our procedure for each embedded struct.
        Wrapper :: struct { using fields: ThreeNamed; }
        ok, text = Toml.type_to_string(Wrapper.{fields=input},, toml=cfg);
        assert(ok && text == "alpha=1\ngamma=3\n", "%", text);
        ok=, wrapped := Toml.string_to_type(text, Wrapper,, toml=cfg);
        assert(ok && wrapped.a == 1 && wrapped.b == 0 && wrapped.c == 3);
    }
}

integer_keys_for_anonymous_members :: () {
    StructHasAnonymous :: struct {
        a: u8;
        struct { b: u8; };
    }

    input := StructHasAnonymous.{a=6, b=8};
    ok, text := Toml.type_to_string(input); assert(ok);
    assert(text == "a=6\nb=8\n", "%", text);
    ok=, plain := Toml.string_to_type("a=4\nb=5\n", StructHasAnonymous); assert(ok);
    assert(plain.a == 4 && plain.b == 5);

    {
        // Name anonymous members by index and skip the usual flattening of using members.
        named_info :: (info: *Type_Info_Struct) -> result:*Type_Info_Struct=null {
            if info != type_info(StructHasAnonymous) return Toml.modify_type_info_cached(info);
            modified := New(Type_Info_Struct, false);
            modified.* = info.*;
            modified.members = array_copy(info.members);
            for *modified.members if !it.name it.name = sprint("%", it_index);
            return modified;
        }

        cfg := context.toml;
        cfg.modify_type_info = named_info;
        ok, text = Toml.type_to_string(input,, toml=cfg); assert(ok);
        assert(text == "a=6\n1.b=8\n", "%", text);
        ok=, decoded := Toml.string_to_type("a=4\n1.b=6\n", StructHasAnonymous,, toml=cfg); assert(ok);
        assert(decoded.a == 4 && decoded.b == 6);
    }
}

arbitrary_binary_encoding :: () {
    Magic_Bytes :: struct { bytes: [3]u8; }
    custom_to_value :: (input: Magic_Bytes) -> ok:=false, toml:Value=.{} {
        result: Value;
        if input.bytes[0] == {
        case 0;
            // Signed little-endian integer in the last two bytes.
            number: s16;
            memcpy(*number, *input.bytes[1], 2);
            array_add(*result.table, .{key="flag", value=.{kind=.STRING, string_value="A"}},
                                     .{key="signed", value=.{kind=.INT, int_value=number}});
        case 1;
            ok, array := context.toml.type_to_value(input.bytes); if !ok return;
            array_add(*result.table, .{key="unaltered", value=array});
        case; return_with_error("Invalid Magic_Bytes: %", input);
        }
        return true, result;
    }

    custom_from_value :: (toml: Value, output: *Magic_Bytes, name:string, parent_name:string) -> ok:=false {
        expect(toml.kind, .TABLE, parent_name, name);
        if toml.table.count == {
        case 2;
            if toml.table[0].key != "flag" || toml.table[1].key != "signed" return_with_error("Expected flag and signed");
            Flag :: enum u8 { A :: 0; }
            flag: Flag;
            number: s16;
            if !context.toml.value_to_type(toml.table[0].value, flag, "flag", name) return;
            if !context.toml.value_to_type(toml.table[1].value, number, "signed", name) return;
            output.bytes[0] = cast(u8, flag);
            memcpy(*output.bytes[1], *number, 2);
        case 1;
            if toml.table[0].key != "unaltered" return_with_error("Expected unaltered");
            if !context.toml.value_to_type(toml.table[0].value, output.bytes, "unaltered", name) return;
            if output.bytes[0] != 1 return_with_error("Expected 0x01 for unaltered Magic_Bytes");
        case; return_with_error("Expected 1 or 2 keys for Magic_Bytes, got %", toml.table.count);
        }
        return true;
    }

    magic := Magic_Bytes.{.[0x00, 0x43, 0xf2]};
    ok, text := Toml.type_to_string(magic); assert(ok);
    assert(text == "flag=\"A\"\nsigned=-3517\n", "%", text);
    ok=, decoded := Toml.string_to_type(text, Magic_Bytes); assert(ok);
    assert(decoded.bytes[0] == 0 && decoded.bytes[1] == 0x43 && decoded.bytes[2] == 0xf2);

    magic.bytes[0] = 1;
    ok, text = Toml.type_to_string(magic); assert(ok);
    assert(text == "unaltered=[1, 67, 242]\n", "%", text);
    ok, decoded = Toml.string_to_type(text, Magic_Bytes); assert(ok);
    assert(decoded.bytes[0] == 1 && decoded.bytes[1] == 0x43 && decoded.bytes[2] == 0xf2);

    magic.bytes[0] = 2;
    ok = Toml.type_to_string(magic); assert(!ok);
    ok = Toml.string_to_type("unaltered=[2, 67, 242, 0]\n", Magic_Bytes); assert(!ok);
}

error_on_superfluous_keys :: () {
    OnlyA :: struct { a: u8; }
    ok := Toml.string_to_type("a=1\nb=2", OnlyA); assert(ok);
    {
        custom_from_value :: (toml: Value, output: *OnlyA, name:string, parent_name:string) -> ok:=false {
            expect(toml.kind, .TABLE, parent_name, name);
            for toml.table if it.key != "a" return_with_error("Superfluous key % in %", it.key, name);
            return Toml.default_value_to_type(toml, output.*, name, parent_name);
        }
        ok = Toml.string_to_type("a=1\nb=2", OnlyA); assert(!ok);
        ok=, valid := Toml.string_to_type("a=3", OnlyA); assert(ok && valid.a == 3);
    }
}

polymorphic_types_like_hashtable_support :: () {
    #import "Hash_Table";

    // Both directions use the declared key type. Only string keys use the raw text.
    custom_to_value :: (table: Table) -> ok:=false, toml:Value=.{} {
        entries: [..]KeyValue;
        for table {
            ok, key := context.toml.type_to_value(it_index); if !ok return;
            ok=, value := context.toml.type_to_value(it); if !ok return;
            str := "";
            #if table.Key_Type == string {
                expect(key.kind, .STRING, "Table", "key");
                str = key.string_value;
            } else {
                builder: String_Builder;
                Toml.inline_value_to_builder(*builder, key);
                str = builder_to_string(*builder);
            }
            array_add(*entries, .{key=str, value=value});
        }
        return true, .{kind=.TABLE, table=entries};
    }

    custom_from_value :: (toml: Value, table: *Table, name:string, parent_name:string) -> ok:=false {
        expect(toml.kind, .TABLE, parent_name, name);
        for entry: toml.table {
            key_value := Value.{kind=.STRING, string_value=entry.key};
            #if table.Key_Type != string {
                // Parse the key separately so the outer document keeps its lookup indexes.
                cfg := context.toml;
                cfg.index_threshold = entry.key.count + 1;
                ok, parsed := Toml.string_to_value_shared_memory(tprint("key = %", entry.key),, temp, toml=cfg);
                if !ok || parsed.table.count != 1 return;
                key_value = parsed.table[0].value;
            }
            key: table.Key_Type;
            if !context.toml.value_to_type(key_value, key, "key", name) return;
            item: table.Value_Type;
            // Pass the destination slot explicitly so this also works when Value_Type is Any.
            if !context.toml.value_to_type(entry.value, Any.{type_info(table.Value_Type), *item}, entry.key, name) return;
            table_add(table, key, item);
        }
        return true;
    }

    Str_To_U8 :: Table(string, u8);
    my_hash_table: Str_To_U8;

    // Serialize the Hash_Table with the custom handler.
    table_add(*my_hash_table, "one", 1);
    table_add(*my_hash_table, "two", 2);
    ok, toml := Toml.type_to_string(my_hash_table); assert(ok);
    assert(toml == "one=1\ntwo=2\n" || toml == "two=2\none=1\n", "%", toml);

    // An enum becomes a TOML string. Keep its quotes so the reader can parse it.
    Fruit :: enum { APPLE; PEAR; }
    fruits: Table(Fruit, u8);
    table_add(*fruits, .PEAR, 3);
    ok=, fruit_text := Toml.type_to_string(fruits); assert(ok);
    ok=, decoded := Toml.string_to_type(fruit_text, Table(Fruit, u8)); assert(ok);
    ok=, pears := table_find(*decoded, .PEAR);
    assert(ok && pears == 3 && decoded.count == 1, "%", fruit_text);

    // Table with complex key
    The_Key :: struct { id: u32; }
    The_Key_Table :: Table(The_Key, u8, k => k.id, (k1, k2) => k1.id == k2.id);

    // The same handlers also work with struct keys.
    s_table: The_Key_Table;
    table_add(*s_table, .{id=2}, 8);
    ok=, s_toml := Toml.type_to_string(s_table); assert(ok);
    assert(s_toml == "\"{id=2}\"=8\n", "%", s_toml);

    // Deserialize the Hash_Table with a custom handler.
    ok, my_hash_table = Toml.string_to_type("three=3\nfour=4\n", Str_To_U8); assert(ok);
    assert(my_hash_table.count == 2);
    ok=, three:= table_find(*my_hash_table, "three"); assert(ok);
    ok=, four := table_find(*my_hash_table, "four");  assert(ok);
    assert(three == 3 && four == 4, "%", my_hash_table);

    // We can also deserialize Table's with complex types like The_Key_Table with user structs as keys
    ok=, my_struct_table := Toml.string_to_type("\"{id = 7}\"=3\n\"{id = 6}\"=4\n", The_Key_Table); assert(ok);
    assert(my_struct_table.count == 2);
    ok=, key1 := table_find(*my_struct_table, .{id=7}); assert(ok);
    ok=, key2 := table_find(*my_struct_table, .{id=6}); assert(ok);
    assert(key1 == 3 && key2 == 4, "%", my_struct_table);

    // Combine two parametric handlers. A Box is stored as its item, so there is no
    // extra "item" key in the document. The Mode handler still runs inside the box.
    Mode :: enum { SLOW; FAST; }
    Box :: struct (T: Type) { item: T; }
    Config :: struct {
        values: Table(string, Box(Mode));
        other: Table(string, u8);
        count: int;
    }

    custom_to_value :: (mode: Mode) -> ok:=false, value:Value=.{} {
        return true, .{kind=.INT, int_value=ifx mode == .FAST then 11 else 10};
    }
    custom_from_value :: (v: Value, p: *Mode, name: string, parent: string) -> ok:=false {
        if v.kind != .INT || (v.int_value != 10 && v.int_value != 11) return;
        p.* = ifx v.int_value == 11 then Mode.FAST else Mode.SLOW;
        return true;
    }

    custom_to_value :: (box: Box) -> ok:=false, value:Value=.{} {
        ok, result := context.toml.type_to_value(box.item);
        return ok, result;
    }
    custom_from_value :: (v: Value, p: *Box, name: string, parent: string) -> ok:=false {
        return context.toml.value_to_type(v, Any.{type_info(p.T), *p.item}, name, parent);
    }

    c: Config;
    c.count = 7;
    table_add(*c.values, "first", Box(Mode).{item=.FAST});
    table_add(*c.other, "second", 9);
    ok=, text := Toml.type_to_string(c);
    assert(ok && text == "values.first=11\nother.second=9\ncount=7\n", "%", text);
    read, out := Toml.string_to_type(text, Config);
    assert(read && out.count == 7);
    found, item := table_find(*out.values, "first");
    assert(found && item.item == .FAST);
    another, number := table_find(*out.other, "second");
    assert(another && number == 9);

    // The explicit destination descriptor in the Box reader also works for an Any item.
    box_ok, boxed := Toml.type_to_value(Box(Any).{});
    assert(box_ok && boxed == context.toml.null_value);
    unbox_ok, unboxed := Toml.value_to_type(Value.{kind=.INT, int_value=7}, Box(Any));
    assert(unbox_ok && unboxed.item.type == type_info(Value));
    assert(unboxed.item.value_pointer.(*Value).int_value == 7);
}

using Toml :: #import, file "../module.jai";
#import "Basic";
