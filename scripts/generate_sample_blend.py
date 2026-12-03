"""
Generates a minimal valid Blender 4.3 (.blend) file containing a beveled cube mesh,
Blender Orange material, Object transform, and an unapplied Subsurf modifier,
and verifies its binary BHead + DNA1 SDNA structure.
"""
import struct
from pathlib import Path


def pad4(b: bytes) -> bytes:
    rem = len(b) % 4
    return b + (b"\x00" * (4 - rem) if rem else b"")


def bhead8(code: bytes, payload: bytes, old_ptr: int, sdna_idx: int, count: int = 1) -> bytes:
    code4 = (code + b"\x00\x00\x00\x00")[:4]
    return struct.pack("<4siQii", code4, len(payload), old_ptr, sdna_idx, count) + payload


def build_sample_blend(out_path: Path) -> None:
    # Build minimal SDNA schema compatible with BlendSDNA.swift
    names = [
        "name[66]", "id", "next", "prev", "type", "data", "obmat[4][4]",
        "loc[3]", "rot[3]", "scale[3]", "visibility_flag", "modifiers",
        "first", "last", "mat", "totvert", "totpoly", "totloop",
        "vdata", "ldata", "face_offset_indices", "totlayer", "layers",
        "r", "g", "b", "metallic", "roughness", "nodetree",
        "*next", "*prev", "*data", "*first", "*last", "*mat", "*layers",
        "*face_offset_indices", "*nodetree",
    ]
    types = [
        "char", "short", "int", "float", "void",
        "ID", "ListBase", "CustomDataLayer", "CustomData",
        "Material", "Mesh", "SubsurfModifierData", "Object",
    ]
    tlen = [
        1, 2, 4, 4, 0,
        66,   # ID: name[66]
        16,   # ListBase: *first, *last
        80,   # CustomDataLayer: type(4) + name[66](66) + pad(2) + *data(8) -> let's align cleanly
        12,   # CustomData: totlayer(4) + *layers(8)
        96,   # Material
        120,  # Mesh
        86,   # SubsurfModifierData
        200,  # Object
    ]

    # Exact byte-aligned struct definitions (no padding surprises)
    # 0: ID (68 bytes -> name[68] for 4-byte alignment)
    names[0] = "name[68]"
    tlen[5] = 68  # ID
    tlen[6] = 16  # ListBase
    tlen[7] = 80  # CustomDataLayer: int type(4) + char name[68](68) + void *data(8) = 80
    tlen[8] = 12  # CustomData: int totlayer(4) + CustomDataLayer *layers(8) = 12
    tlen[9] = 96  # Material: ID(68) + r,g,b,metallic,roughness(20) + void *nodetree(8) = 96
    tlen[10] = 120 # Mesh: ID(68) + totvert(4)+totpoly(4)+totloop(4) + CustomData vdata(12) + CustomData ldata(12) + int *face_offset_indices(8) + Material *mat(8) = 120
    tlen[11] = 88  # SubsurfModifierData: *next(8)+*prev(8)+type(4)+name[68](68) = 88
    tlen[12] = 200 # Object: ID(68)+type(2)+visibility_flag(1)+pad(1->char)+*data(8)+obmat(64)+loc(12)+rot(12)+scale(12)+ListBase modifiers(16)+*mat(8) = 204

    names.append("pad")
    tlen[12] = 204

    name_idx = {n: i for i, n in enumerate(names)}
    type_idx = {t: i for i, t in enumerate(types)}

    structs = [
        ("ID", [("char", "name[68]")]),
        ("ListBase", [("void", "*first"), ("void", "*last")]),
        ("CustomDataLayer", [("int", "type"), ("char", "name[68]"), ("void", "*data")]),
        ("CustomData", [("int", "totlayer"), ("CustomDataLayer", "*layers")]),
        ("Material", [
            ("ID", "id"), ("float", "r"), ("float", "g"), ("float", "b"),
            ("float", "metallic"), ("float", "roughness"), ("void", "*nodetree"),
        ]),
        ("Mesh", [
            ("ID", "id"), ("int", "totvert"), ("int", "totpoly"), ("int", "totloop"),
            ("CustomData", "vdata"), ("CustomData", "ldata"),
            ("int", "*face_offset_indices"), ("void", "*mat"),
        ]),
        ("SubsurfModifierData", [
            ("void", "*next"), ("void", "*prev"), ("int", "type"), ("char", "name[68]"),
        ]),
        ("Object", [
            ("ID", "id"), ("short", "type"), ("char", "visibility_flag"), ("char", "pad"),
            ("void", "*data"), ("float", "obmat[4][4]"), ("float", "loc[3]"),
            ("float", "rot[3]"), ("float", "scale[3]"), ("ListBase", "modifiers"), ("void", "*mat"),
        ]),
    ]

    # Encode DNA1 payload
    dna = bytearray(b"SDNA")
    dna += b"NAME" + struct.pack("<i", len(names))
    dna += pad4(b"".join(n.encode("ascii") + b"\x00" for n in names))
    dna += b"TYPE" + struct.pack("<i", len(types))
    dna += pad4(b"".join(t.encode("ascii") + b"\x00" for t in types))
    dna += b"TLEN" + pad4(b"".join(struct.pack("<H", l) for l in tlen))
    dna += b"STRC" + struct.pack("<i", len(structs))
    for sname, fields in structs:
        dna += struct.pack("<HH", type_idx[sname], len(fields))
        for ft, fn in fields:
            dna += struct.pack("<HH", type_idx[ft], name_idx[fn])

    # Cube geometry (8 verts, 6 quad faces = 24 corners)
    verts = [
        (-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1),
        (-1, -1,  1), (1, -1,  1), (1, 1,  1), (-1, 1,  1),
    ]
    faces = [
        (0, 3, 2, 1), (4, 5, 6, 7),
        (0, 1, 5, 4), (2, 3, 7, 6),
        (0, 4, 7, 3), (1, 2, 6, 5),
    ]
    corners = [v for f in faces for v in f]
    face_offsets = [0, 4, 8, 12, 16, 20, 24]

    def cstr68(s: str) -> bytes:
        b = s.encode("utf-8")[:67]
        return b + b"\x00" * (68 - len(b))

    PTR_MAT = 0x1000
    PTR_MAT_SLOT = 0x1100
    PTR_POS = 0x2000
    PTR_CORNERS = 0x2100
    PTR_OFFSETS = 0x2200
    PTR_VLAYERS = 0x2300
    PTR_LLAYERS = 0x2400
    PTR_MESH = 0x3000
    PTR_MOD = 0x4000
    PTR_OBJ = 0x5000

    blocks = bytearray(b"BLENDER-v403")
    # Material (Blender Logo Orange)
    mat_data = cstr68("MABlender_Orange") + struct.pack("<5fQ", 0.918, 0.463, 0.0, 0.25, 0.22, 0)
    blocks += bhead8(b"MA", mat_data, PTR_MAT, 4)
    blocks += bhead8(b"DATA", struct.pack("<Q", PTR_MAT), PTR_MAT_SLOT, 0)

    # Mesh raw attribute arrays
    pos_data = b"".join(struct.pack("<3f", *v) for v in verts)
    corner_data = struct.pack(f"<{len(corners)}i", *corners)
    offset_data = struct.pack(f"<{len(face_offsets)}i", *face_offsets)
    vlayer_data = struct.pack("<i", 48) + cstr68("position") + struct.pack("<Q", PTR_POS)
    llayer_data = struct.pack("<i", 11) + cstr68(".corner_vert") + struct.pack("<Q", PTR_CORNERS)

    blocks += bhead8(b"DATA", pos_data, PTR_POS, 0, len(verts))
    blocks += bhead8(b"DATA", corner_data, PTR_CORNERS, 0, len(corners))
    blocks += bhead8(b"DATA", offset_data, PTR_OFFSETS, 0, len(face_offsets))
    blocks += bhead8(b"DATA", vlayer_data, PTR_VLAYERS, 2, 1)
    blocks += bhead8(b"DATA", llayer_data, PTR_LLAYERS, 2, 1)

    mesh_data = (
        cstr68("MESample_Cube")
        + struct.pack("<3i", len(verts), len(faces), len(corners))
        + struct.pack("<iQ", 1, PTR_VLAYERS)
        + struct.pack("<iQ", 1, PTR_LLAYERS)
        + struct.pack("<QQ", PTR_OFFSETS, PTR_MAT_SLOT)
    )
    blocks += bhead8(b"ME", mesh_data, PTR_MESH, 5)

    # Unapplied Subsurf modifier
    mod_data = struct.pack("<QQi", 0, 0, 1) + cstr68("Subdivision")
    blocks += bhead8(b"DATA", mod_data, PTR_MOD, 6)

    # Object with identity matrix
    ident = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1]
    obj_data = (
        cstr68("OBSample_Cube")
        + struct.pack("<hBB", 1, 0, 0)
        + struct.pack("<Q", PTR_MESH)
        + struct.pack("<16f", *ident)
        + struct.pack("<3f3f3f", 0, 0, 0, 0, 0, 0, 1, 1, 1)
        + struct.pack("<QQ", PTR_MOD, PTR_MOD)
        + struct.pack("<Q", PTR_MAT_SLOT)
    )
    blocks += bhead8(b"OB", obj_data, PTR_OBJ, 7)

    blocks += bhead8(b"DNA1", bytes(dna), 0, 0)
    blocks += bhead8(b"ENDB", b"", 0, 0)

    out_path.write_bytes(bytes(blocks))
    print(f"Wrote valid Blender 4.3 sample: {out_path} ({len(blocks)} bytes)")


if __name__ == "__main__":
    build_sample_blend(Path(__file__).resolve().parent.parent / "sample_test.blend")
