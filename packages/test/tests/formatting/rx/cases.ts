type Case = { name: string; file: string; source: string; expected?: string }

const cases: Array<Case> = [
    {
        name: 'same shape compacts adjacent calls',
        file: 'module.rx',
        source: '<Module>\n  <Call fn="a" in="$in" out="ctx.a" />\n\n\n  <Call fn="b" in="$in" out="ctx.b" />\n</Module>\n',
        expected:
            '<Module>\n    <Call fn="a" in="$in" out="ctx.a" />\n    <Call fn="b" in="$in" out="ctx.b" />\n</Module>\n'
    },
    {
        name: 'different tags separate',
        file: 'module.rx',
        source: '<Module>\n  <Call fn="missing" />\n  <Return value="$in" />\n</Module>\n',
        expected: '<Module>\n    <Call fn="missing" />\n\n    <Return value="$in" />\n</Module>\n'
    },
    {
        name: 'different attribute names separate',
        file: 'module.rx',
        source: '<Module>\n <Call fn="a" />\n <Call service="a" />\n</Module>',
        expected: '<Module>\n    <Call fn="a" />\n\n    <Call service="a" />\n</Module>'
    },
    {
        name: 'attribute order is preserved and part of shape',
        file: 'module.rx',
        source: '<Module>\n <Call fn="a" in="$in" />\n <Call in="$in" fn="b" />\n</Module>',
        expected: '<Module>\n    <Call fn="a" in="$in" />\n\n    <Call in="$in" fn="b" />\n</Module>'
    },
    {
        name: 'nested multiline blocks separate and trim edges',
        file: 'module.rx',
        source: '<Module>\n\n <Task>\n\n  <Call fn="a" />\n\n </Task>\n <Task>\n  <Call fn="b" />\n </Task>\n\n</Module>\n',
        expected:
            '<Module>\n    <Task>\n        <Call fn="a" />\n    </Task>\n\n    <Task>\n        <Call fn="b" />\n    </Task>\n</Module>\n'
    },
    {
        name: 'same physical line remains unchanged',
        file: 'module.rx',
        source: '<Module><Call fn="a"/><Return value="$in"/></Module>'
    },
    {
        name: 'standalone comment stays with following group',
        file: 'module.rx',
        source: '<Module>\n <Call fn="a" />\n <!-- 后一组 > 不改变 -->\n <Return value="$in" />\n</Module>\n',
        expected:
            '<Module>\n    <Call fn="a" />\n\n    <!-- 后一组 > 不改变 -->\n    <Return value="$in" />\n</Module>\n'
    },
    {
        name: 'trailing comment stays with previous group',
        file: 'module.rx',
        source: '<Module>\n <Call fn="a" /> <!-- keep -->\n <Return value="$in" />\n</Module>\n',
        expected: '<Module>\n    <Call fn="a" /> <!-- keep -->\n\n    <Return value="$in" />\n</Module>\n'
    },
    {
        name: 'quotes entities and angle brackets remain verbatim',
        file: 'module.rx',
        source: '<Unknown>\n <A value=\'a > b &amp; c " /&gt;\' />\n <B value="&quot;文本&quot; &lt;x&gt;" />\n</Unknown>\n',
        expected:
            '<Unknown>\n    <A value=\'a > b &amp; c " /&gt;\' />\n\n    <B value="&quot;文本&quot; &lt;x&gt;" />\n</Unknown>\n'
    },
    {
        name: 'CDATA retains tags and internal blank lines',
        file: 'module.rx',
        source: '<Module>\n <![CDATA[<Call>\n\n  keep > & raw\n</Call>]]>\n\n <Return value="$in" />\n</Module>\n'
    },
    {
        name: 'mixed text retains parent gaps',
        file: 'module.rx',
        source: '<Unknown>before\n\n <A />\n\n middle\n <B />\n\n after</Unknown>\n'
    },
    {
        name: 'multiline attribute names use four space indentation',
        file: 'module.rx',
        source: '<Module>\n <Call\n   fn="a"\n   in="$in" />\n <Call fn="b" in="$in" />\n</Module>\n',
        expected:
            '<Module>\n    <Call\n        fn="a"\n        in="$in"\n    />\n\n    <Call fn="b" in="$in" />\n</Module>\n'
    },
    {
        name: 'empty paired root trims interior blank lines',
        file: 'module.rx',
        source: '<Module>\n\n\n</Module>\n',
        expected: '<Module>\n</Module>\n'
    },
    {
        name: 'self closing root is stable',
        file: 'module.rx',
        source: '<Module />\n'
    },
    {
        name: 'Store suffix does not trigger orchestration build',
        file: 'state.rx',
        source: '<Module>\n <State from="./counter.state" as="counter" />\n\n <Call fn="increment" in={$state.counter.value} />\n <Return value={$ctx.increment} />\n</Module>\n',
        expected:
            '<Module>\n    <State from="./counter.state" as="counter" />\n\n    <Call fn="increment" in={$state.counter.value} />\n\n    <Return value={$ctx.increment} />\n</Module>\n'
    },
    {
        name: 'Gateway suffix and nonexistent services remain formatable',
        file: 'http.gateway.rx',
        source: '<Gateway>\n\n <Route method="GET" path="/a" service="missing" />\n\n <Route method="POST" path="/b" service="absent" />\n</Gateway>\n',
        expected:
            '<Gateway>\n    <Route method="GET" path="/a" service="missing" />\n    <Route method="POST" path="/b" service="absent" />\n</Gateway>\n'
    },
    {
        name: 'Prefix declarations hoist to top of Module sorted alphabetically by as',
        file: 'prefix_hoist.rx',
        source: '<Module>\n    <Type from="@alpha/model" as="Model" />\n\n    <Args in={Model.Input} out={Model.Output} />\n\n    <Prefix as="zeta" from="^anc/zeta" />\n    <Call fn="@zeta/step" in={$in} />\n    <Prefix as="alpha" from="./alpha" />\n\n    <Return value={$ctx.step} />\n</Module>\n',
        expected:
            '<Module>\n    <Prefix as="alpha" from="./alpha" />\n    <Prefix as="zeta" from="^anc/zeta" />\n\n    <Type from="@alpha/model" as="Model" />\n\n    <Args in={Model.Input} out={Model.Output} />\n\n    <Call fn="@zeta/step" in={$in} />\n\n    <Return value={$ctx.step} />\n</Module>\n'
    },
    {
        name: 'Prefix and attribute ..1/ and ..2/ paths normalize to ../ and ../../',
        file: 'normalize_paths.rx',
        source: '<Module>\n    <Prefix as="p" from="..1/sub" />\n\n    <Type from="..1/model" as="Model" />\n\n    <Args in={Model.Input} out={Model.Output} />\n\n    <Call module="..1/flow" in={$in} />\n    <Call fn="..2/ops.normalize" in={$ctx.flow} />\n\n    <Return value={$ctx.normalize} />\n</Module>\n',
        expected:
            '<Module>\n    <Prefix as="p" from="../sub" />\n\n    <Type from="../model" as="Model" />\n\n    <Args in={Model.Input} out={Model.Output} />\n\n    <Call module="../flow" in={$in} />\n\n    <Call fn="../../ops.normalize" />\n\n    <Return value={$ctx.normalize} />\n</Module>\n'
    },
    {
        name: 'normalized Prefix and relative attributes are idempotent',
        file: 'normalize_idempotent.rx',
        source: '<Module>\n    <Prefix as="alpha" from="../sub" />\n    <Prefix as="beta" from="..3/deep" />\n\n    <Type from="../model" as="Model" />\n\n    <Args in={Model.Input} out={Model.Output} />\n\n    <Call module="../flow" in={$in} />\n\n    <Call fn="../../ops.normalize" />\n\n    <Return value={$ctx.normalize} />\n</Module>\n'
    },
    {
        name: 'Prefix and Call >=3-level ../../../ and ../../../../ fold to ..3/ and ..4/',
        file: 'fold_deep_paths.rx',
        source: '<Module>\n    <Prefix as="p" from="../../../../base" />\n\n    <Args in={u64} out={u64} />\n\n    <Call fn="../../../helper" in={$in} />\n\n    <Return value={$ctx.helper} />\n</Module>\n',
        expected:
            '<Module>\n    <Prefix as="p" from="..4/base" />\n\n    <Args in={u64} out={u64} />\n\n    <Call fn="..3/helper" in={$in} />\n\n    <Return value={$ctx.helper} />\n</Module>\n'
    },
    {
        name: 'folded ..3/ and ..4/ Prefix and Call paths are idempotent',
        file: 'fold_deep_paths_idempotent.rx',
        source: '<Module>\n    <Prefix as="p" from="..4/base" />\n\n    <Args in={u64} out={u64} />\n\n    <Call fn="..3/helper" in={$in} />\n\n    <Return value={$ctx.helper} />\n</Module>\n'
    },
    {
        name: 'nested container Provider indentation separates self-closing Provider and compacts child calls',
        file: 'provider_container.rx',
        source: '<Module>\n <Provider capability="fs" with="std:test/fs" />\n <Provider capability="logger" with="std:test/log">\n  <Provider capability="logger.error" with="wrap_api">\n   <Call fn="a" />\n\n\n   <Call fn="b" />\n  </Provider>\n  <Call fn="c" />\n </Provider>\n</Module>\n',
        expected:
            '<Module>\n    <Provider capability="fs" with="std:test/fs" />\n\n    <Provider capability="logger" with="std:test/log">\n        <Provider capability="logger.error" with="wrap_api">\n            <Call fn="a" />\n            <Call fn="b" />\n        </Provider>\n\n        <Call fn="c" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'multiline container Provider attributes indent closing angle bracket and body',
        file: 'provider_multiline.rx',
        source: '<Module>\n <Provider\n  capability="logger"\n  with="std:test/log">\n  <Call fn="a" />\n </Provider>\n</Module>\n',
        expected:
            '<Module>\n    <Provider\n        capability="logger"\n        with="std:test/log"\n    >\n        <Call fn="a" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'formatted multiline and nested container Providers are idempotent',
        file: 'provider_multiline_idempotent.rx',
        source: '<Module>\n    <Provider capability="fs" with="std:test/fs" />\n\n    <Provider\n        capability="logger"\n        with="std:test/log"\n    >\n        <Provider capability="logger.error" with="wrap_api">\n            <Call fn="a" />\n            <Call fn="b" />\n        </Provider>\n\n        <Call fn="c" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'single-line Provider with args formats nested body and stays single-line',
        file: 'provider_args_single.rx',
        source: '<Module>\n <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>\n  <Call fn="a" />\n\n\n  <Call fn="b" />\n </Provider>\n</Module>\n',
        expected:
            '<Module>\n    <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>\n        <Call fn="a" />\n        <Call fn="b" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'multiline Provider with args formats attribute indentation and closing bracket',
        file: 'provider_args_multiline.rx',
        source: '<Module>\n <Provider\n  capability="logger.error"\n  with="tag_error"\n  args={{ name: "api" }}>\n  <Call fn="a" />\n </Provider>\n</Module>\n',
        expected:
            '<Module>\n    <Provider\n        capability="logger.error"\n        with="tag_error"\n        args={{ name: "api" }}\n    >\n        <Call fn="a" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'formatted single-line and multiline Provider with args are idempotent',
        file: 'provider_args_idempotent.rx',
        source: '<Module>\n    <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>\n        <Provider\n            capability="logger.error"\n            with="tag_error"\n            args={{ name: "db" }}\n        >\n            <Call fn="a" />\n        </Provider>\n\n        <Call fn="b" />\n    </Provider>\n</Module>\n'
    },
    {
        name: 'multiline Call and If attributes with subtraction and hyphenated strings format idempotently',
        file: 'subtraction_and_hyphen_strings.rx',
        source: '<Module>\n    <If on={($in.total_count - $in.skip_count) > 0}>\n        <Call\n            fn="process"\n            in={{ label: ($in.flag ? "alpha-beta-gamma-delta" : "epsilon-zeta-eta-theta"), delta: ($in.left_offset - $in.right_offset) }}\n        />\n    </If>\n</Module>\n',
        expected:
            '<Module>\n    <If on={($in.total_count - $in.skip_count) > 0}>\n        <Call\n            fn="process"\n            in={{\n                label: ($in.flag ? "alpha-beta-gamma-delta" : "epsilon-zeta-eta-theta"),\n                delta: ($in.left_offset - $in.right_offset)\n            }}\n        />\n    </If>\n</Module>\n'
    },
    {
        name: 'condition bullet list and four-element array preserve wrapping idempotently',
        file: 'condition_and_array_wrapping.rx',
        source: '<Module>\n    <If on={(\n - $in.enabled\n - and !$in.cancelled\n)}>\n        <Call\n            fn="apply"\n            in={[1, 2, 3, 4]}\n        />\n    </If>\n</Module>\n',
        expected:
            '<Module>\n    <If\n        on={(\n            - $in.enabled\n            - and !$in.cancelled\n        )}\n    >\n        <Call\n            fn="apply"\n            in={[\n                1, 2, 3, 4\n            ]}\n        />\n    </If>\n</Module>\n'
    },
    {
        name: 'nested container Provider ref with value and args formats and stays idempotent',
        file: 'provider_ref_container.rx',
        source: '<Module>\n <Call fn="begin_tx" in={$in.account_id} />\n <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>\n  <Provider\n   ref="./workspace.state.work_dir"\n   args={$in.request_id}>\n   <Call fn="stage" in={$in.files} />\n   <Call fn="commit_tx" />\n  </Provider>\n </Provider>\n <Return value={$ctx.stage} />\n</Module>\n',
        expected:
            '<Module>\n    <Call fn="begin_tx" in={$in.account_id} />\n\n    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>\n        <Provider\n            ref="./workspace.state.work_dir"\n            args={$in.request_id}\n        >\n            <Call fn="stage" in={$in.files} />\n\n            <Call fn="commit_tx" />\n        </Provider>\n    </Provider>\n\n    <Return value={$ctx.stage} />\n</Module>\n'
    },
    {
        name: 'self-closing Provider ref with value and args formats and stays idempotent',
        file: 'provider_ref_self_closing.rx',
        source: '<Module>\n <Provider ref="./workspace.state.work_dir" args={$in.request_id} />\n <Call fn="begin_tx" in={$in.account_id} />\n <Provider\n  ref="./db.state.current_tx"\n  value={$ctx.begin_tx} />\n <Call fn="stage" in={$in.files} />\n <Return value={$ctx.stage} />\n</Module>\n',
        expected:
            '<Module>\n    <Provider ref="./workspace.state.work_dir" args={$in.request_id} />\n\n    <Call fn="begin_tx" in={$in.account_id} />\n\n    <Provider\n        ref="./db.state.current_tx"\n        value={$ctx.begin_tx}\n    />\n\n    <Call fn="stage" in={$in.files} />\n\n    <Return value={$ctx.stage} />\n</Module>\n'
    }
]

export default cases
