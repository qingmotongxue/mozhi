using System.Drawing;

namespace Mozhi.Core;

public enum DropPlacement { Child, Before, After }
public readonly record struct TopicDrop(string Target, DropPlacement Placement, bool Right);

public readonly record struct TopicDropTarget(string Id, RectangleF Bounds, bool GrowsRight, bool AllowsSiblings, bool BalancedRoot)
{
    public (TopicDrop Drop, float Distance)? Candidate(PointF point, float unit, TopicDrop? previous)
    {
        if (!RectangleF.Inflate(Bounds, 57 * unit, 57 * unit).Contains(point)) return null;
        var prior = previous?.Target == Id ? previous : null;
        float midX = Bounds.Left + Bounds.Width / 2, midY = Bounds.Top + Bounds.Height / 2;
        bool right = BalancedRoot ? (Math.Abs(point.X - midX) < 4 * unit && prior.HasValue
            ? prior.Value.Right : point.X >= midX) : GrowsRight;
        float outside = right ? point.X - Bounds.Right : Bounds.Left - point.X;
        float inward = right ? Bounds.Left - point.X : point.X - Bounds.Right;
        var edge = point.Y < midY ? DropPlacement.Before : DropPlacement.After;
        float distanceToEdge = Math.Min(point.Y - Bounds.Top, Bounds.Bottom - point.Y);
        float band = Math.Min(Bounds.Height * .23f, 8 * unit), hysteresis = Math.Min(3 * unit, band / 2);
        band += prior?.Placement == edge ? hysteresis : prior?.Placement == DropPlacement.Child ? -hysteresis : 0;
        DropPlacement placement;
        float distance;
        if (Bounds.Contains(point))
        {
            placement = AllowsSiblings && distanceToEdge < band ? edge : DropPlacement.Child;
            distance = -16 * unit;
        }
        else if (outside >= 0 && outside <= (prior?.Placement == DropPlacement.Child ? 57 : 52) * unit &&
                 distanceToEdge >= -(prior?.Placement == DropPlacement.Child ? 5 : 2) * unit)
        {
            placement = DropPlacement.Child;
            distance = float.Hypot(outside, Math.Max(0, -distanceToEdge));
        }
        else if (AllowsSiblings && distanceToEdge <= band && distanceToEdge >= -(prior?.Placement == edge ? 34 : 29) * unit &&
                 inward <= 42 * unit && outside <= 9 * unit)
        {
            placement = edge;
            distance = float.Hypot(Math.Max(0, -distanceToEdge), Math.Max(0, Math.Max(inward, outside)));
        }
        else return null;
        var drop = new TopicDrop(Id, placement, right);
        return (drop, distance - (drop == previous ? 5 * unit : 0));
    }

    public (TopicDrop Drop, float Distance)? EdgeContact(RectangleF moving, PointF pointer, float unit, TopicDrop? previous)
    {
        float midX = Bounds.Left + Bounds.Width / 2;
        bool right = BalancedRoot ? moving.Left + moving.Width / 2 >= midX : GrowsRight;
        float gap = right ? moving.Left - Bounds.Right : Bounds.Left - moving.Right;
        float grip = right ? pointer.X - moving.Left : moving.Right - pointer.X;
        var drop = new TopicDrop(Id, DropPlacement.Child, right);
        float slack = previous == drop ? 5 * unit : 0;
        if (grip <= 52 * unit || gap < -5 * unit - slack || gap > 12 * unit + slack) return null;
        float offset = Math.Abs(moving.Top + moving.Height / 2 - Bounds.Top - Bounds.Height / 2);
        return offset <= Bounds.Height / 2 + slack ? (drop, 128 * unit + Math.Abs(gap) + offset - slack) : null;
    }
}

public sealed partial class Sheet
{
    public bool MoveTopic(string id, TopicDrop? drop, PointF position)
    {
        var source = Find(id);
        if (source.Parent is null || source.Group is not ("attached" or "detached")) return false;
        var root = Root;
        if (drop is null && source.Group == "detached" && source.Parent.Id == root.Id)
        {
            if (source.Topic.Position == position) return false;
            source.Topic.SetPosition(position);
            return true;
        }
        var from = source.Parent.Children(source.Group);
        int fromIndex = from.FindIndex(t => t.Id == id);
        int rightCount = root.RightCount(root.Children().Count);
        bool fromRoot = source.Parent.Id == root.Id && source.Group == "attached";
        bool fromRight = fromRoot && fromIndex < rightCount;
        var parent = root;
        string group = drop is null ? "detached" : "attached";
        int index;
        bool toRight = false;
        if (drop is { } chosen)
        {
            var target = Find(chosen.Target);
            if (chosen.Target == id || (chosen.Placement != DropPlacement.Child && target.Group != "attached")) return false;
            bool child = chosen.Placement == DropPlacement.Child;
            parent = child ? target.Topic : target.Parent!;
            int depth = child ? target.Depth + 1 : target.Depth;
            if (Walk(source.Topic).Any(row => row.Topic.Id == parent.Id || row.Depth + depth >= 192)) return false;
            var children = parent.Children();
            bool balancedRoot = parent.Id == root.Id && root.BalancedLayout;
            if (child)
            {
                toRight = chosen.Right;
                if (balancedRoot && fromRoot && fromRight == toRight) return false;
                index = balancedRoot ? rightCount : children.Count;
            }
            else
            {
                index = children.FindIndex(t => t.Id == target.Topic.Id);
                if (index < 0) return false;
                toRight = index < rightCount;
                if ((chosen.Placement == DropPlacement.After) != (balancedRoot && !toRight)) index++;
            }
        }
        else index = root.Children(group).Count;

        bool sameGroup = parent.Id == source.Parent.Id && group == source.Group;
        if (sameGroup && fromIndex < index) index--;
        if (sameGroup && index == fromIndex && !(fromRoot && root.BalancedLayout && fromRight != toRight)) return false;
        if (source.Group == "attached")
        {
            if (sameGroup) source.Parent.UpdateRanges(fromIndex, deleting: false, movedTo: index);
            else
            {
                // Removing the only member of a summary also removes its summary topic.
                foreach (var summaryId in source.Parent.SummaryTopicsCoveringOnly(fromIndex))
                {
                    var summary = source.Parent.Children("summary").FirstOrDefault(t => t.Id == summaryId);
                    if (summary != null && Walk(summary).Any(row => row.Topic.Id == parent.Id)) return false;
                }
                source.Parent.UpdateRanges(fromIndex, deleting: true);
            }
        }
        source.Topic.Detach();
        parent.InsertExisting(source.Topic, group, index, updateRanges: !sameGroup);
        bool toRoot = parent.Id == root.Id && group == "attached";
        if (root.BalancedLayout && (fromRoot || toRoot))
            root.SetRightCount(rightCount - (fromRight ? 1 : 0) + (toRoot && toRight ? 1 : 0));
        if (drop is null) source.Topic.SetPosition(position);
        else
        {
            source.Topic.ClearPosition();
            if (drop.Value.Placement == DropPlacement.Child) parent.Folded = false;
        }
        return true;
    }
}
