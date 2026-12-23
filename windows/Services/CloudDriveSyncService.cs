using System.Text.Json;
using System.Text.Json.Serialization;
using AIExamSlash.Models;

namespace AIExamSlash.Services;

/// <summary>
/// 跨端云盘双向同步引擎（兼容 macOS / iPadOS 的 baitizhan_sync_v1.json 协议）。
/// 支持 iCloud Drive for Windows、OneDrive 或任意本地/云端共享文件夹。
/// </summary>
public static class CloudDriveSyncService
{
    public const string SyncFileName = "baitizhan_sync_v1.json";

    private static readonly JsonSerializerOptions WireJsonOpts = new()
    {
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    public sealed record MergeOutcome(
        CloudSyncSnapshotDto Merged,
        Dictionary<string, string> LocalIdRemap,
        bool NeedsCloudWrite,
        bool LocalChanged);

    public sealed record SyncIOOutcome(
        CloudSyncSnapshotDto Merged,
        Dictionary<string, string> LocalIdRemap,
        bool HadRemoteChanges,
        bool DidWriteCloud,
        string? RemoteDevice,
        DateTime? FinalWriteUtc);

    public static string? DetectDefaultICloudDriveFolder()
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var candidates = new[]
        {
            Path.Combine(userProfile, "iCloudDrive"),
            Path.Combine(userProfile, "OneDrive")
        };
        return candidates.FirstOrDefault(Directory.Exists);
    }

    public static SyncIOOutcome PerformSync(string folderPath, CloudSyncSnapshotDto local)
    {
        if (string.IsNullOrWhiteSpace(folderPath) || !Directory.Exists(folderPath))
            throw new DirectoryNotFoundException("同步目录不存在或尚未就绪，请检查云盘文件夹路径。");

        var filePath = Path.Combine(folderPath, SyncFileName);
        CloudSyncSnapshotDto? remote = null;

        if (File.Exists(filePath))
        {
            string raw = ReadAllTextWithRetry(filePath);
            try
            {
                remote = JsonSerializer.Deserialize<CloudSyncSnapshotDto>(raw, WireJsonOpts);
                if (remote is null)
                    throw new InvalidDataException("云端同步文件解析为空对象，为防覆盖已中止写入。");
            }
            catch (Exception ex) when (ex is not InvalidDataException)
            {
                throw new InvalidDataException($"云端同步文件格式异常（为防覆盖已中止写入）：{ex.Message}", ex);
            }
        }

        MergeOutcome outcome;
        string? remoteDevice;
        if (remote is not null)
        {
            outcome = MergeSnapshots(local, remote);
            remoteDevice = remote.DeviceName;
        }
        else
        {
            outcome = new MergeOutcome(local, new Dictionary<string, string>(), true, false);
            remoteDevice = null;
        }

        var didWriteCloud = false;
        if (outcome.NeedsCloudWrite)
        {
            var payload = JsonSerializer.Serialize(outcome.Merged, WireJsonOpts);
            WriteAtomicWithRetry(filePath, payload);
            didWriteCloud = true;
        }

        DateTime? finalUtc = File.Exists(filePath) ? File.GetLastWriteTimeUtc(filePath) : null;
        return new SyncIOOutcome(
            outcome.Merged,
            outcome.LocalIdRemap,
            outcome.LocalChanged,
            didWriteCloud,
            remoteDevice,
            finalUtc);
    }

    private static string ReadAllTextWithRetry(string filePath)
    {
        Exception? lastErr = null;
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                using var sr = new StreamReader(fs);
                return sr.ReadToEnd();
            }
            catch (IOException ex)
            {
                lastErr = ex;
                Thread.Sleep(250);
            }
        }
        throw new IOException($"无法读取云端同步文件（可能正在被云盘客户端占用，已中止写入以防覆盖）：{lastErr?.Message}", lastErr);
    }

    private static void WriteAtomicWithRetry(string filePath, string content)
    {
        var dir = Path.GetDirectoryName(filePath)!;
        var tmpPath = Path.Combine(dir, $".{SyncFileName}.{Guid.NewGuid():N}.tmp");
        Exception? lastErr = null;
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                File.WriteAllText(tmpPath, content);
                File.Move(tmpPath, filePath, overwrite: true);
                return;
            }
            catch (IOException ex)
            {
                lastErr = ex;
                try { if (File.Exists(tmpPath)) File.Delete(tmpPath); } catch { }
                Thread.Sleep(250);
            }
        }
        throw new IOException($"写入云端同步文件失败：{lastErr?.Message}", lastErr);
    }

    private static string NormalizeBankKey(string name) => (name ?? "").Trim().ToLowerInvariant();

    /// <summary>确定性规范 ID（与 macOS / iPadOS 完全一致，保证三端收敛到同一个 bankId）</summary>
    private static string ChooseCanonicalBankId(string idA, string idB)
    {
        if (idA == CourseBank.BuiltInAiIntro.Id) return idA;
        if (idB == CourseBank.BuiltInAiIntro.Id) return idB;
        return string.CompareOrdinal(idA, idB) <= 0 ? idA : idB;
    }

    public static MergeOutcome MergeSnapshots(CloudSyncSnapshotDto local, CloudSyncSnapshotDto remote)
    {
        // 0. 合并删除墓碑
        var mergedDeleted = new Dictionary<string, double>(local.DeletedBanks ?? new Dictionary<string, double>());
        if (remote.DeletedBanks is not null)
        {
            foreach (var (bid, ts) in remote.DeletedBanks)
                mergedDeleted[bid] = Math.Max(mergedDeleted.GetValueOrDefault(bid), ts);
        }

        // 1. 建立双端规范科目 ID 映射
        var localIdRemap = new Dictionary<string, string>();
        var remoteIdRemap = new Dictionary<string, string>();
        var canonicalByName = new Dictionary<string, string>();
        var allCanonicalIds = new List<string>();
        var bankMetaByCanonical = new Dictionary<string, (CloudBankDto Bank, double UpdatedAt)>();

        void RegisterBank(CloudBankDto bank, double updatedAt, bool isRemote)
        {
            var nameKey = NormalizeBankKey(bank.Name);
            var canonicalId = bank.Id;

            if (canonicalByName.TryGetValue(nameKey, out var existingId) && existingId != bank.Id)
            {
                var chosen = ChooseCanonicalBankId(existingId, bank.Id);
                if (chosen != existingId)
                {
                    canonicalByName[nameKey] = chosen;
                    foreach (var k in localIdRemap.Where(kv => kv.Value == existingId).Select(kv => kv.Key).ToList())
                        localIdRemap[k] = chosen;
                    foreach (var k in remoteIdRemap.Where(kv => kv.Value == existingId).Select(kv => kv.Key).ToList())
                        remoteIdRemap[k] = chosen;
                    if (bankMetaByCanonical.Remove(existingId, out var prev))
                    {
                        var moved = new CloudBankDto
                        {
                            Id = chosen,
                            Name = prev.Bank.Name,
                            Icon = prev.Bank.Icon,
                            DomainDescription = prev.Bank.DomainDescription,
                            ErrorTaxonomy = new List<string>(prev.Bank.ErrorTaxonomy),
                            FocusDimensions = prev.Bank.FocusDimensions,
                            IsBuiltIn = prev.Bank.IsBuiltIn,
                            QuestionCount = prev.Bank.QuestionCount
                        };
                        bankMetaByCanonical[chosen] = (moved, prev.UpdatedAt);
                    }
                    var idx = allCanonicalIds.IndexOf(existingId);
                    if (idx >= 0) allCanonicalIds[idx] = chosen;
                }
                canonicalId = chosen;
            }
            else
            {
                canonicalByName[nameKey] = canonicalId;
            }

            if (isRemote) remoteIdRemap[bank.Id] = canonicalId;
            else localIdRemap[bank.Id] = canonicalId;

            var normalized = new CloudBankDto
            {
                Id = canonicalId,
                Name = bank.Name,
                Icon = bank.Icon,
                DomainDescription = bank.DomainDescription,
                ErrorTaxonomy = new List<string>(bank.ErrorTaxonomy),
                FocusDimensions = bank.FocusDimensions,
                IsBuiltIn = bank.IsBuiltIn || canonicalId == CourseBank.BuiltInAiIntro.Id,
                QuestionCount = bank.QuestionCount
            };

            if (bankMetaByCanonical.TryGetValue(canonicalId, out var existing))
            {
                if (updatedAt > existing.UpdatedAt)
                    bankMetaByCanonical[canonicalId] = (normalized, updatedAt);
            }
            else
            {
                bankMetaByCanonical[canonicalId] = (normalized, updatedAt);
                if (!allCanonicalIds.Contains(canonicalId))
                    allCanonicalIds.Add(canonicalId);
            }
        }

        foreach (var lb in local.Banks)
        {
            var ts = local.BankStates.TryGetValue(lb.Id, out var st) ? st.UpdatedAt : 0;
            RegisterBank(lb, ts, false);
        }
        foreach (var rb in remote.Banks)
        {
            var ts = remote.BankStates.TryGetValue(rb.Id, out var st) ? st.UpdatedAt : 0;
            RegisterBank(rb, ts, true);
        }

        // 过滤已被墓碑删除的科目
        var mergedBanks = new List<CloudBankDto>();
        foreach (var cid in allCanonicalIds)
        {
            if (!bankMetaByCanonical.TryGetValue(cid, out var meta)) continue;
            var localIds = localIdRemap.Where(kv => kv.Value == cid).Select(kv => kv.Key).ToList();
            var remoteIds = remoteIdRemap.Where(kv => kv.Value == cid).Select(kv => kv.Key).ToList();
            var relatedIds = new HashSet<string>(localIds.Concat(remoteIds)) { cid };

            var latestDelete = relatedIds.Select(id => mergedDeleted.GetValueOrDefault(id)).DefaultIfEmpty(0).Max();
            var latestUpdate = Math.Max(
                localIds.Select(id => local.BankStates.TryGetValue(id, out var st) ? st.UpdatedAt : 0).DefaultIfEmpty(0).Max(),
                remoteIds.Select(id => remote.BankStates.TryGetValue(id, out var st) ? st.UpdatedAt : 0).DefaultIfEmpty(0).Max());

            if (!meta.Bank.IsBuiltIn && latestDelete > 0 && latestDelete > latestUpdate)
                continue;

            mergedBanks.Add(meta.Bank);
        }

        // 2. 合并各科目题目（按题干并集去重）
        var mergedQuestions = new Dictionary<string, List<Question>>();
        foreach (var b in mergedBanks)
        {
            var localIds = localIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();
            var remoteIds = remoteIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();

            var localQs = localIds.SelectMany(id => local.BankQuestions.GetValueOrDefault(id) ?? new List<Question>()).ToList();
            var remoteQs = remoteIds.SelectMany(id => remote.BankQuestions.GetValueOrDefault(id) ?? new List<Question>()).ToList();

            if (localQs.Count == 0)
            {
                mergedQuestions[b.Id] = remoteQs;
            }
            else if (remoteQs.Count == 0)
            {
                mergedQuestions[b.Id] = localQs;
            }
            else
            {
                var result = new List<Question>(localQs);
                var seenIds = new HashSet<int>(localQs.Select(q => q.Id));
                var seenStems = new HashSet<string>(localQs.Select(q => (q.Stem ?? "").Trim()));
                var maxId = localQs.Max(q => q.Id);

                foreach (var rq in remoteQs)
                {
                    var st = (rq.Stem ?? "").Trim();
                    if (!seenStems.Add(st)) continue;
                    var assignedId = seenIds.Contains(rq.Id) ? (maxId + 1) : rq.Id;
                    maxId = Math.Max(maxId, assignedId);
                    seenIds.Add(assignedId);
                    result.Add(new Question
                    {
                        Id = assignedId,
                        ChapterId = rq.ChapterId,
                        ChapterLabel = rq.ChapterLabel,
                        Source = rq.Source,
                        Num = assignedId,
                        Type = rq.Type,
                        Stem = rq.Stem,
                        Options = rq.Options,
                        Answer = rq.Answer,
                        Explanation = rq.Explanation,
                        KnowledgePoint = rq.KnowledgePoint,
                        IsKey = rq.IsKey,
                        Tag = rq.Tag
                    });
                }
                mergedQuestions[b.Id] = result;
            }
            b.QuestionCount = mergedQuestions[b.Id].Count;
        }

        // 3. 合并各科学习状态（历史记录、收藏、已掌握、笔记、AI 诊断、清空时间戳）
        var mergedStates = new Dictionary<string, CloudBankStateDto>();
        foreach (var b in mergedBanks)
        {
            var localIds = localIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();
            var remoteIds = remoteIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();

            var lState = localIds.Where(id => local.BankStates.ContainsKey(id)).Select(id => local.BankStates[id]).OrderByDescending(s => s.UpdatedAt).FirstOrDefault();
            var rState = remoteIds.Where(id => remote.BankStates.ContainsKey(id)).Select(id => remote.BankStates[id]).OrderByDescending(s => s.UpdatedAt).FirstOrDefault();

            if (lState is not null && rState is not null)
            {
                var lCleared = lState.ClearedAt ?? 0;
                var rCleared = rState.ClearedAt ?? 0;

                if (rCleared > lState.UpdatedAt && rCleared >= lCleared)
                {
                    mergedStates[b.Id] = new CloudBankStateDto
                    {
                        History = new Dictionary<int, StudyRecord>(rState.History),
                        Favorites = new List<int>(rState.Favorites),
                        Mastered = new List<int>(rState.Mastered),
                        Notes = rState.Notes ?? (lState.Notes ?? new Dictionary<int, string>()),
                        LastAiReport = rState.LastAiReport,
                        LastAiTime = rState.LastAiTime,
                        UpdatedAt = rState.UpdatedAt,
                        ClearedAt = rState.ClearedAt
                    };
                    continue;
                }
                if (lCleared > rState.UpdatedAt && lCleared > rCleared)
                {
                    mergedStates[b.Id] = new CloudBankStateDto
                    {
                        History = new Dictionary<int, StudyRecord>(lState.History),
                        Favorites = new List<int>(lState.Favorites),
                        Mastered = new List<int>(lState.Mastered),
                        Notes = (lState.Notes is { Count: > 0 }) ? lState.Notes : (rState.Notes ?? new Dictionary<int, string>()),
                        LastAiReport = lState.LastAiReport,
                        LastAiTime = lState.LastAiTime,
                        UpdatedAt = lState.UpdatedAt,
                        ClearedAt = lState.ClearedAt
                    };
                    continue;
                }

                var hist = new Dictionary<int, StudyRecord>();
                foreach (var (qid, rec) in lState.History)
                    hist[qid] = new StudyRecord { Attempts = rec.Attempts, Wrongs = rec.Wrongs, LastWrongChoice = rec.LastWrongChoice };

                foreach (var (qid, rRec) in rState.History)
                {
                    if (hist.TryGetValue(qid, out var lRec))
                    {
                        lRec.Attempts = Math.Max(lRec.Attempts, rRec.Attempts);
                        lRec.Wrongs = Math.Max(lRec.Wrongs, rRec.Wrongs);
                        if (rState.UpdatedAt >= lState.UpdatedAt && !string.IsNullOrEmpty(rRec.LastWrongChoice))
                            lRec.LastWrongChoice = rRec.LastWrongChoice;
                    }
                    else
                    {
                        hist[qid] = new StudyRecord { Attempts = rRec.Attempts, Wrongs = rRec.Wrongs, LastWrongChoice = rRec.LastWrongChoice };
                    }
                }

                var remoteNewer = rState.UpdatedAt > lState.UpdatedAt;
                List<int> favs;
                List<int> mast;
                if (lState.UpdatedAt == 0 && rState.UpdatedAt == 0)
                {
                    favs = lState.Favorites.Union(rState.Favorites).OrderBy(x => x).ToList();
                    mast = lState.Mastered.Union(rState.Mastered).OrderBy(x => x).ToList();
                }
                else
                {
                    favs = new List<int>(remoteNewer ? rState.Favorites : lState.Favorites);
                    mast = new List<int>(remoteNewer ? rState.Mastered : lState.Mastered);
                }

                var mergedNotes = new Dictionary<int, string>(lState.Notes ?? new Dictionary<int, string>());
                if (rState.Notes is not null)
                {
                    foreach (var (qid, rNote) in rState.Notes)
                    {
                        var rTrim = (rNote ?? "").Trim();
                        if (!mergedNotes.ContainsKey(qid))
                        {
                            if (!string.IsNullOrEmpty(rTrim)) mergedNotes[qid] = rNote!;
                        }
                        else if (remoteNewer)
                        {
                            if (string.IsNullOrEmpty(rTrim)) mergedNotes.Remove(qid);
                            else mergedNotes[qid] = rNote!;
                        }
                    }
                }

                string rep;
                string repTime;
                if (remoteNewer && !string.IsNullOrEmpty(rState.LastAiReport))
                {
                    rep = rState.LastAiReport;
                    repTime = rState.LastAiTime;
                }
                else if (!string.IsNullOrEmpty(lState.LastAiReport))
                {
                    rep = lState.LastAiReport;
                    repTime = lState.LastAiTime;
                }
                else
                {
                    rep = rState.LastAiReport;
                    repTime = rState.LastAiTime;
                }

                List<int>? mergedRemovedWrong;
                if (rState.RemovedFromWrong is not null)
                {
                    var lRem = lState.RemovedFromWrong ?? new List<int>();
                    if (lState.UpdatedAt == 0 && rState.UpdatedAt == 0)
                        mergedRemovedWrong = lRem.Union(rState.RemovedFromWrong).OrderBy(x => x).ToList();
                    else
                        mergedRemovedWrong = new List<int>(remoteNewer ? rState.RemovedFromWrong : lRem);
                }
                else
                {
                    mergedRemovedWrong = lState.RemovedFromWrong is not null ? new List<int>(lState.RemovedFromWrong) : null;
                }

                var mergedCleared = Math.Max(lCleared, rCleared);
                mergedStates[b.Id] = new CloudBankStateDto
                {
                    History = hist,
                    Favorites = favs,
                    Mastered = mast,
                    RemovedFromWrong = mergedRemovedWrong,
                    Notes = mergedNotes,
                    LastAiReport = rep,
                    LastAiTime = repTime,
                    UpdatedAt = Math.Max(lState.UpdatedAt, rState.UpdatedAt),
                    ClearedAt = mergedCleared > 0 ? mergedCleared : null
                };
            }
            else if (lState is not null)
            {
                mergedStates[b.Id] = lState;
            }
            else if (rState is not null)
            {
                rState.Notes ??= new Dictionary<int, string>();
                mergedStates[b.Id] = rState;
            }
        }

        // 4. 合并刷题断点
        var validBankIds = new HashSet<string>(mergedBanks.Select(b => b.Id));
        var mergedCheckpoints = new Dictionary<string, PracticeCheckpoint>();

        void IngestCheckpoints(Dictionary<string, PracticeCheckpoint> source, Dictionary<string, string> remap)
        {
            foreach (var (rawKey, cp) in source)
            {
                var mappedKey = rawKey;
                var targetBankId = "";
                var sep = rawKey.IndexOf('|');
                if (sep >= 0)
                {
                    var rawBid = rawKey[..sep];
                    var canonical = remap.GetValueOrDefault(rawBid, rawBid);
                    targetBankId = canonical;
                    mappedKey = canonical + rawKey[sep..];
                }
                if (!string.IsNullOrEmpty(targetBankId) && !validBankIds.Contains(targetBankId))
                    continue;

                if (mergedCheckpoints.TryGetValue(mappedKey, out var existing))
                {
                    if ((cp.UpdatedAt ?? 0) > (existing.UpdatedAt ?? 0))
                        mergedCheckpoints[mappedKey] = cp;
                }
                else
                {
                    mergedCheckpoints[mappedKey] = cp;
                }
            }
        }

        IngestCheckpoints(local.Checkpoints, localIdRemap);
        IngestCheckpoints(remote.Checkpoints, remoteIdRemap);

        // 5. 合并历次模拟考试记录（按 record.Id 并集去重，按交卷时间升序）
        var mergedExamRecords = new Dictionary<string, List<ExamSessionRecord>>();
        foreach (var b in mergedBanks)
        {
            var localIds = localIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();
            var remoteIds = remoteIdRemap.Where(kv => kv.Value == b.Id).Select(kv => kv.Key).ToList();
            var byRecId = new Dictionary<string, ExamSessionRecord>();

            void IngestRecords(Dictionary<string, List<ExamSessionRecord>>? map, List<string> ids)
            {
                if (map is null) return;
                foreach (var srcId in ids)
                {
                    if (!map.TryGetValue(srcId, out var list)) continue;
                    foreach (var r in list)
                    {
                        var norm = new ExamSessionRecord
                        {
                            Id = r.Id,
                            BankId = b.Id,
                            BankName = b.Name,
                            StartedAt = r.StartedAt,
                            FinishedAt = r.FinishedAt,
                            DurationSeconds = r.DurationSeconds,
                            TotalScore = r.TotalScore,
                            EarnedScore = r.EarnedScore,
                            Percentage = r.Percentage,
                            CorrectCount = r.CorrectCount,
                            WrongCount = r.WrongCount,
                            TotalCount = r.TotalCount,
                            TypeConfig = new Dictionary<string, int>(r.TypeConfig),
                            Answers = new List<ExamAnswerRecord>(r.Answers),
                            AiWeaknessAnalysis = r.AiWeaknessAnalysis
                        };
                        if (byRecId.TryGetValue(r.Id, out var existing))
                        {
                            if (string.IsNullOrEmpty(existing.AiWeaknessAnalysis) && !string.IsNullOrEmpty(norm.AiWeaknessAnalysis))
                                byRecId[r.Id] = norm;
                        }
                        else
                        {
                            byRecId[r.Id] = norm;
                        }
                    }
                }
            }

            IngestRecords(local.ExamRecords, localIds);
            IngestRecords(remote.ExamRecords, remoteIds);

            var sorted = byRecId.Values.OrderBy(r => r.FinishedAt).ToList();
            if (sorted.Count > 0) mergedExamRecords[b.Id] = sorted;
        }

        var remoteNewerGlobal = remote.UpdatedAt > local.UpdatedAt;
        var merged = new CloudSyncSnapshotDto
        {
            SchemaVersion = 1,
            UpdatedAt = Math.Max(local.UpdatedAt, remote.UpdatedAt),
            DeviceName = local.DeviceName,
            Banks = mergedBanks,
            BankQuestions = mergedQuestions,
            BankStates = mergedStates,
            Checkpoints = mergedCheckpoints,
            ExamRecords = mergedExamRecords.Count > 0 ? mergedExamRecords : null,
            DeletedBanks = mergedDeleted.Count > 0 ? mergedDeleted : null,
            AllShortAnswerMode = remoteNewerGlobal ? (remote.AllShortAnswerMode ?? local.AllShortAnswerMode) : local.AllShortAnswerMode,
            ShuffleOrder = remoteNewerGlobal ? (remote.ShuffleOrder ?? local.ShuffleOrder) : local.ShuffleOrder
        };

        var needsCloudWrite = !SnapshotsSemanticallyEqual(merged, remote);
        var localChanged = !SnapshotsSemanticallyEqual(merged, local);
        return new MergeOutcome(merged, localIdRemap, needsCloudWrite, localChanged);
    }

    private static bool SnapshotsSemanticallyEqual(CloudSyncSnapshotDto a, CloudSyncSnapshotDto b)
    {
        return SemanticSignature(a) == SemanticSignature(b);
    }

    private static string SemanticSignature(CloudSyncSnapshotDto s)
    {
        var normalized = new
        {
            banks = s.Banks.OrderBy(b => b.Id, StringComparer.Ordinal).ToList(),
            bankQuestions = s.BankQuestions.OrderBy(kv => kv.Key, StringComparer.Ordinal)
                .ToDictionary(kv => kv.Key, kv => kv.Value),
            bankStates = s.BankStates.OrderBy(kv => kv.Key, StringComparer.Ordinal)
                .ToDictionary(kv => kv.Key, kv => new
                {
                    history = kv.Value.History.OrderBy(h => h.Key).ToDictionary(h => h.Key, h => h.Value),
                    favorites = kv.Value.Favorites.OrderBy(x => x).ToList(),
                    mastered = kv.Value.Mastered.OrderBy(x => x).ToList(),
                    removedFromWrong = (kv.Value.RemovedFromWrong ?? new List<int>()).OrderBy(x => x).ToList(),
                    notes = (kv.Value.Notes ?? new Dictionary<int, string>()).OrderBy(n => n.Key).ToDictionary(n => n.Key, n => n.Value),
                    kv.Value.LastAiReport,
                    kv.Value.LastAiTime,
                    kv.Value.UpdatedAt,
                    kv.Value.ClearedAt
                }),
            checkpoints = s.Checkpoints.OrderBy(kv => kv.Key, StringComparer.Ordinal)
                .ToDictionary(kv => kv.Key, kv => kv.Value),
            examRecords = (s.ExamRecords ?? new Dictionary<string, List<ExamSessionRecord>>())
                .OrderBy(kv => kv.Key, StringComparer.Ordinal)
                .ToDictionary(kv => kv.Key, kv => kv.Value),
            deletedBanks = (s.DeletedBanks ?? new Dictionary<string, double>()).OrderBy(kv => kv.Key, StringComparer.Ordinal)
                .ToDictionary(kv => kv.Key, kv => kv.Value)
        };
        return JsonSerializer.Serialize(normalized, WireJsonOpts);
    }
}
