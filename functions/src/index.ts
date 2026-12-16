import { onCall } from "firebase-functions/v2/https";
import { initializeApp } from "firebase-admin/app";

import { requireMember } from "./access";

initializeApp();

export { addAccount, syncAccounts, equip, equipTarget, spendCapital, syncIfStale, syncAllAccounts } from "./sync";
export { deployStatus, deployAIs, setGithubRepo, testAis } from "./github";
export { previewDeploy } from "./hqDeploy";
export { setDeployMode, startDeploy, deployAccount } from "./hqDeployRun";
export { listVersions, checkOnline } from "./deployOnline";
export { ticketDeploy, ticketLaunch } from "./ticketDeploy";
export { gardenStatus, fightOpponents, startFights, refreshFights } from "./fights";

// Vérifie la chaîne app -> fonction -> droit de membre.
export const ping = onCall(async (req) => {
  await requireMember(req);
  return { ok: true };
});
export { explainStats, setClaudeKey } from "./claude";
export { setMember } from "./members";
export { recommend, decideRecommendation } from "./recommend";
export { lwImage, lwAsset } from "./images";
export { fightForPlayer } from "./fightForPlayer";
export { classicTournamentFights } from "./classicTournamentFights";
export { buyItem } from "./market";
export { leekAiSettings, requestAiChange, themedSpeech } from "./aiSettings";
export { reviewFights, reviewIssue } from "./review";
export { analyzeFights, analyzeFight, analyzeReports, autoAnalyzeReports } from "./analysis";
export { adviseLeek, askAdvice } from "./advice";
export { askStatsQuestion } from "./statsQuestions";
export { markStatsDays, refreshStats } from "./statsDaysStore";
export { versionHistory } from "./versions";
export { exportFights } from "./exportFights";
export { archiveFights, syncFights } from "./archive";
export { syncTickets, decideTicket } from "./tickets";
export { startTestSeries, playTestSeries } from "./testFights";
export { replayChallenge } from "./replay";
export { startTurnReplay, followTurnReplay } from "./turnReplay";
export { runEngineProbe, followEngineProbe, engineTournamentOptions } from "./engineProbe";
export { leekAiChoices, setLeekAi } from "./leekAi";
export { syncAiTournament } from "./aiTournament";
export { syncAiTournamentResults } from "./aiTournamentResults";
export { tournamentHourly } from "./tournamentHourly";
