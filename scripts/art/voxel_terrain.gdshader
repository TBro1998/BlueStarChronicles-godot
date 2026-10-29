shader_type spatial;
render_mode cull_back, diffuse_burley;

// 平滑体素地表着色器。几何来自 VoxelMesherTransvoxel（SDF），每个顶点的材质 id 放在 CUSTOM1.x。
// 顶面（法线朝上）画草地／土／雪，侧面和陡坡画岩石，两者按法线 y 分量混合，
// 混合边缘用世界坐标噪声打散，所以草地边界是不规则的，不是一条直线。

// 由体素引擎自动赋值：位掩码，标记哪几个面有低一级 LOD 的邻居。
uniform int u_transition_mask;

uniform vec3 grass_light : source_color = vec3(0.36, 0.55, 0.22);
uniform vec3 grass_dark : source_color = vec3(0.20, 0.38, 0.14);
uniform vec3 rock_light : source_color = vec3(0.52, 0.49, 0.45);
uniform vec3 rock_dark : source_color = vec3(0.29, 0.28, 0.28);
// 法线 y 低于 grass_start 全是岩石，高于 grass_end 全是草。
uniform float grass_start = 0.60;
uniform float grass_end = 0.82;
uniform float detail_scale = 0.9;

varying vec3 v_pos;
varying vec3 v_normal;
varying vec4 v_ids;

float get_transvoxel_secondary_factor(int idata) {
    int transition_mask = u_transition_mask & 0xff;
    int cell_border_mask = (idata >> 0) & 63;
    int vertex_border_mask = (idata >> 8) & 63;
    int m = transition_mask & cell_border_mask;
    float t = float(m != 0);
    t *= float((vertex_border_mask & ~transition_mask) == 0);
    return t;
}

vec3 get_transvoxel_position(vec3 vertex_pos, vec4 fdata) {
    int idata = floatBitsToInt(fdata.a);
    float secondary_factor = get_transvoxel_secondary_factor(idata);
    vec3 secondary_position = fdata.xyz;
    vec3 pos = mix(vertex_pos, secondary_position, secondary_factor);
    int itransition = (idata >> 16) & 0xff;
    float transition_cull = float(itransition == 0 || (itransition & u_transition_mask) != 0);
    pos *= transition_cull;
    return pos;
}

vec4 decode_8bit_vec4(float v) {
    uint i = floatBitsToUint(v);
    return vec4(
        float(i & uint(0xff)),
        float((i >> uint(8)) & uint(0xff)),
        float((i >> uint(16)) & uint(0xff)),
        float((i >> uint(24)) & uint(0xff)));
}

float hash13(vec3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

float vnoise(vec3 p) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash13(i);
    float n100 = hash13(i + vec3(1.0, 0.0, 0.0));
    float n010 = hash13(i + vec3(0.0, 1.0, 0.0));
    float n110 = hash13(i + vec3(1.0, 1.0, 0.0));
    float n001 = hash13(i + vec3(0.0, 0.0, 1.0));
    float n101 = hash13(i + vec3(1.0, 0.0, 1.0));
    float n011 = hash13(i + vec3(0.0, 1.0, 1.0));
    float n111 = hash13(i + vec3(1.0, 1.0, 1.0));
    return mix(mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
               mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y), f.z);
}

float fbm(vec3 p) {
    return vnoise(p) * 0.55 + vnoise(p * 2.07) * 0.30 + vnoise(p * 4.3) * 0.15;
}

void vertex() {
    VERTEX = get_transvoxel_position(VERTEX, CUSTOM0);
    v_ids = decode_8bit_vec4(CUSTOM1.x);
    v_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
    v_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

vec3 rock_colour(vec3 p, vec3 n) {
    // 岩层：竖直方向压缩的噪声，侧面读成水平层理；顶面退化成斑驳。
    float strata = fbm(vec3(p.x * 0.35, p.y * 2.6, p.z * 0.35) * detail_scale);
    float grain = fbm(p * 3.1 * detail_scale);
    float t = clamp(strata * 0.7 + grain * 0.45, 0.0, 1.0);
    return mix(rock_dark, rock_light, t);
}

void fragment() {
    vec3 n = normalize(v_normal);
    int id = int(v_ids.x + 0.5);
    vec3 rock = rock_colour(v_pos, n);

    // 草地边缘用噪声扰动阈值，边界沿坡面呈不规则的舌状。
    float ragged = (fbm(v_pos * 1.3) - 0.5) * 0.22;
    float top = smoothstep(grass_start, grass_end, clamp(n.y + ragged, 0.0, 1.0));

    float patch = fbm(v_pos * 0.45 * detail_scale);
    vec3 grass = mix(grass_dark, grass_light, clamp(patch * 1.2 + fbm(v_pos * 5.0) * 0.25, 0.0, 1.0));
    vec3 soil = mix(vec3(0.33, 0.23, 0.15), vec3(0.46, 0.33, 0.21), patch);
    vec3 col = rock;

    if (id == 3) {            // GRASS：顶面草地，侧面岩石
        // 灾后百年的荒芜地表：用世界坐标上的连续噪声，把草地与裸土、碎石、锈迹按斑块混在一起。
        // 噪声只看位置、不看地类栅格，所以没有笔直的方块边界。
        float waste = fbm(v_pos * 0.07 + vec3(11.0, 0.0, 5.0));
        float bare = smoothstep(0.50, 0.66, waste + (fbm(v_pos * 0.9) - 0.5) * 0.25);
        float debris = smoothstep(0.62, 0.78, fbm(v_pos * 0.16 + vec3(3.0, 7.0, 1.0)));
        float rust = smoothstep(0.70, 0.85, fbm(v_pos * 0.31 + vec3(19.0, 2.0, 9.0)));
        vec3 ground = mix(grass, soil, bare);
        ground = mix(ground, mix(vec3(0.44, 0.42, 0.39), vec3(0.56, 0.53, 0.49), patch), debris);
        ground = mix(ground, vec3(0.45, 0.27, 0.17), rust * 0.55);
        col = mix(rock, ground, top);
    } else if (id == 2) {     // DIRT：顶面土，侧面岩石
        col = mix(rock * 0.9, soil, top);
    } else if (id == 4) {     // SAND：顶面沙，侧面（河岸、深坑壁）岩石
        col = mix(rock, mix(vec3(0.72, 0.66, 0.48), vec3(0.82, 0.76, 0.56), patch), top);
    } else if (id == 9) {     // SNOW
        col = mix(rock, vec3(0.90, 0.92, 0.95), top);
    } else if (id == 6) {     // CLAY
        col = mix(vec3(0.50, 0.38, 0.30), vec3(0.60, 0.46, 0.36), patch);
    } else if (id == 8) {     // BEDROCK
        col = rock * 0.45;
    } else if (id == 11) {    // RUIN_CONCRETE
        col = mix(vec3(0.55, 0.54, 0.52), vec3(0.68, 0.66, 0.63), patch);
    } else if (id == 12) {    // RUIN_REBAR
        col = mix(vec3(0.40, 0.26, 0.19), vec3(0.52, 0.34, 0.24), patch);
    } else if (id == 13) {    // RUIN_SLAG
        col = mix(vec3(0.20, 0.20, 0.23), vec3(0.32, 0.32, 0.36), patch);
    } else if (id == 14) {    // RUBBLE
        col = mix(vec3(0.44, 0.42, 0.39), vec3(0.56, 0.53, 0.49), patch);
    } else if (id == 29) {    // COMPACTED：压平的地面，不长草
        col = mix(vec3(0.40, 0.39, 0.37), vec3(0.50, 0.48, 0.45), patch);
    } else if (id >= 15 && id <= 17) {   // 矿脉：岩石里带金属色
        vec3 tint = id == 15 ? vec3(0.42, 0.52, 0.58) : (id == 16 ? vec3(0.58, 0.54, 0.30) : vec3(0.50, 0.34, 0.52));
        col = mix(rock, tint, 0.55);
    }

    ALBEDO = col;
    ROUGHNESS = 0.95;
    SPECULAR = 0.1;
}
