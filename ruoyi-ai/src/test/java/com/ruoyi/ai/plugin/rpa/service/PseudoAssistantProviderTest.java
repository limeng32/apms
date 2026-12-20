package com.ruoyi.ai.plugin.rpa.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.util.Collections;
import java.util.Set;
import org.junit.jupiter.api.Test;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantAction;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantChatRequest;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantPrincipal;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantReply;

class PseudoAssistantProviderTest
{
    private static final String COMBO_PATH = "/testings/combo-dispatch";
    private static final String DISPATCH_PATH = "/testings/dispatch";
    private static final String REPORT_PATH = "/analytics/report-center";

    private final PseudoAssistantProvider provider = new PseudoAssistantProvider();

    @Test
    void comboScoreNavigatesToScoreTabWithoutCalculatePermissionOrDialog()
    {
        AssistantAction action = reply("组合评分怎么算", principal(Set.of(COMBO_PATH), Set.of())).getAction();

        assertEquals("navigate", action.getType());
        assertEquals(COMBO_PATH, action.getPath());
        assertEquals("score", action.getTabKey());
        assertNull(action.getDialogKey());
        assertNull(action.getConfirm());
        assertNull(action.getRequiresPerm());
    }

    @Test
    void comboScoreNavigationIsSameWhenUserCanCalculate()
    {
        AssistantAction action = reply("组合评分怎么算",
                principal(Set.of(COMBO_PATH), Set.of("apms:comboScore:calculate"))).getAction();

        assertEquals("navigate", action.getType());
        assertEquals("score", action.getTabKey());
        assertNull(action.getDialogKey(), "本批只切页，不自动打开批量计算弹窗");
    }

    @Test
    void comboScoreHasNoActionWithoutPagePermission()
    {
        AssistantReply reply = reply("组合评分怎么算", principal(Set.of(DISPATCH_PATH), Set.of()));
        assertNull(reply.getAction());
    }

    @Test
    void importWithoutAddPermissionFallsBackToPlainM1Navigation()
    {
        AssistantAction action = reply("怎么导入成绩",
                principal(Set.of(DISPATCH_PATH), Set.of())).getAction();

        assertEquals("navigate", action.getType());
        assertEquals(DISPATCH_PATH, action.getPath());
        assertNull(action.getTabKey(), "无导入权限的既有回退不得顺带改变默认页签");
        assertNull(action.getDialogKey());
    }

    @Test
    void importWithAddPermissionKeepsDialogPrecedingTab()
    {
        AssistantAction action = reply("怎么导入成绩",
                principal(Set.of(DISPATCH_PATH), Set.of("apms:testResult:add"))).getAction();

        assertEquals("openDialog", action.getType());
        assertEquals("result", action.getTabKey());
        assertEquals("result-import-dialog", action.getDialogKey());
        assertEquals(Boolean.TRUE, action.getConfirm());
    }

    @Test
    void reportGenerateOpensEmptyDialogOnlyWithPermission()
    {
        AssistantAction action = reply("生成一份报告",
                principal(Set.of(REPORT_PATH), Set.of("apms:report:generate"))).getAction();

        assertEquals("openDialog", action.getType());
        assertEquals(REPORT_PATH, action.getPath());
        assertEquals("report-generate-dialog", action.getDialogKey());
        assertEquals(Boolean.TRUE, action.getConfirm());
        assertEquals(Collections.singletonList("apms:report:generate"), action.getRequiresPerm());
        assertNull(action.getTabKey());
    }

    @Test
    void reportGenerateWithoutPermissionFallsBackToNavigation()
    {
        AssistantAction action = reply("生成一份报告", principal(Set.of(REPORT_PATH), Set.of())).getAction();

        assertEquals("navigate", action.getType());
        assertEquals(REPORT_PATH, action.getPath());
        assertNull(action.getDialogKey());
        assertNull(action.getConfirm());
    }

    @Test
    void reportDownloadDoesNotOpenGenerateDialog()
    {
        AssistantReply reply = reply("下载报告",
                principal(Set.of(REPORT_PATH), Set.of("apms:report:generate", "apms:report:download")));

        assertEquals("REPORT_DOWNLOAD", reply.getIntent());
        assertEquals("navigate", reply.getAction().getType());
        assertNull(reply.getAction().getDialogKey());
    }

    @Test
    void reportGenerateHasNoActionWithoutPagePermission()
    {
        AssistantReply reply = reply("生成报告", principal(Set.of(DISPATCH_PATH),
                Set.of("apms:report:generate")));
        assertNull(reply.getAction());
    }

    private AssistantReply reply(String message, AssistantPrincipal principal)
    {
        AssistantChatRequest request = new AssistantChatRequest();
        request.setMessage(message);
        return provider.reply(request, principal);
    }

    private AssistantPrincipal principal(Set<String> paths, Set<String> permissions)
    {
        return new AssistantPrincipal(100L, "tester", permissions, paths, Collections.emptyList());
    }
}
